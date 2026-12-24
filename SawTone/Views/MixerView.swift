//  MixerView.swift — per-application volume, mute and profile.
import SwiftUI

struct MixerView: View {
    @Environment(AppModel.self) private var model
    @State private var showBackground = false
    var body: some View {
        let apps = model.apps.filter { showBackground || !$0.isBackground || !model.mix(for: $0).isDefault || $0.isPlaying }
        Page(title: "Application Mixer", actions: { Toggle("Show background processes", isOn: $showBackground).toggleStyle(LitCheckbox()).font(.label) }) {
            Panel {
                if apps.isEmpty { EmptyNote(title: "No applications are using audio", text: "Apps appear here as soon as they open an audio connection. Start playing something to see it.") }
                ForEach(apps) { app in AppRow(app: app); if app.id != apps.last?.id { Divider().overlay(Theme.stroke) } }
            }
            Panel("How this works") {
                Text("Apps you leave untouched share one capture path. Changing an app’s volume, mute or profile gives it its own path, which interrupts processing for a moment the first time. Up to \(TapPlanner.capacity) apps can have their own path.\n\nLevel meters appear only for apps with their own path; the others show whether they are playing. Safari and other apps built on WebKit play through a shared system process, so macOS does not let them be separated.")
                    .font(.label).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.background(Live(make: { m in let v = VisibilityView(m); v.changed = { [weak m] in m?.mixerIsVisible = $0 }; return v }))
    }
}

private struct AppRow: View {
    @Environment(AppModel.self) private var model
    let app: AudioApp
    var body: some View {
        let mix = model.mix(for: app), excluded = mix.processing == .excluded
        HStack(spacing: 12) {
            Group { if let p = app.path { Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable() } else { Image(systemName: "gearshape.2").foregroundStyle(Theme.tertiary) } }.frame(width: 28, height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                HStack(spacing: 5) {
                    Circle().fill(app.isPlaying ? Theme.ok : Theme.stroke).frame(width: 6, height: 6)
                    if let slot = model.meterSlot(for: app), !excluded { ActivityBar(slot: slot).id(slot).frame(width: 70, height: 4) } else { Text(app.isPlaying ? "Playing" : "Idle").font(.caption11).foregroundStyle(Theme.tertiary) }
                }
            }.frame(width: 150, alignment: .leading)
            Button { edit { $0.muted.toggle() } } label: { Image(systemName: mix.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 16, height: 14) }.buttonStyle(QuietButton(prominent: mix.muted)).disabled(excluded).accessibilityLabel(mix.muted ? "Unmute \(app.name)" : "Mute \(app.name)")
            HorizontalSlider(value: Binding(get: { mix.gain }, set: { v in edit { $0.gain = abs(v) < 0.4 ? 0 : v } }), range: AppMixSettings.gainRange, reset: 0, label: "\(app.name) volume", format: Format.db).disabled(excluded)
            NumberField(value: mix.gain, range: AppMixSettings.gainRange, width: 68, label: "\(app.name) volume", format: { Format.gainOrOff($0, floor: -60) }) { v in edit { $0.gain = v } }.disabled(excluded)
            Picker("Processing", selection: Binding(get: { mix.processing }, set: { p in edit { $0.processing = p; if p == .preset, $0.presetID == nil { $0.presetID = model.presets.first?.id } } })) {
                Text("Main sound").tag(AppMixSettings.Processing.main); Text("Own preset").tag(AppMixSettings.Processing.preset); Text("Volume only").tag(AppMixSettings.Processing.direct); Text("Excluded").tag(AppMixSettings.Processing.excluded)
            }.labelsHidden().controlSize(.small).frame(width: 118)
            PresetPicker(title: "Preset for \(app.name)", selection: mix.presetID) { id in edit { $0.presetID = id } }.frame(width: 130).opacity(mix.processing == .preset ? 1 : 0).disabled(mix.processing != .preset)
        }.padding(.vertical, 3)
    }
    private func edit(_ change: (inout AppMixSettings) -> Void) { var m = model.mix(for: app); change(&m); model.setMix(m, for: app) }
}

private struct ActivityBar: View {
    let slot: Int
    var body: some View { Live(make: { m in LiveBarView(m, .leading) { [slot] in (LevelMeter.x($0.meters.sourceLevels[slot] ?? -90), Ink.ok) } }).accessibilityHidden(true) }
}
