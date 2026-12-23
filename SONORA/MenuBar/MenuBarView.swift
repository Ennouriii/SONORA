//  MenuBarView.swift — quick controls from the menu bar.
import SwiftUI

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    let openMain: () -> Void
    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 1) { Text("SONORA").font(.system(size: 13, weight: .bold)).kerning(1.5); Text(EngineText.title(model.engineInfo.state, bypass: model.bypass)).font(.caption11).foregroundStyle(Theme.secondary) }
                Spacer(); Toggle("SONORA", isOn: $model.isOn).toggleStyle(.switch).labelsHidden().tint(Theme.accent)
            }
            if model.engineInfo.permissionSuspect { Text("macOS is not passing audio to SONORA. Open the main window to fix this.").font(.caption11).foregroundStyle(Theme.accent).fixedSize(horizontal: false, vertical: true) }
            VStack(spacing: 4) { LevelMeter(channel: model.meters.output[0], label: "L"); LevelMeter(channel: model.meters.output[1], label: "R") }
            HStack(spacing: 8) {
                Button { model.master.muted.toggle() } label: { Image(systemName: model.master.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 16, height: 14) }.buttonStyle(QuietButton(prominent: model.master.muted)).accessibilityLabel(model.master.muted ? "Unmute" : "Mute")
                HorizontalSlider(value: Binding(get: { VolumeKnob.position(gain: model.master.gain) }, set: { model.setOutputGain(VolumeKnob.gain(position: $0)) }), range: 0...1, reset: VolumeKnob.unity, label: "Volume", format: { Format.gainOrOff(VolumeKnob.gain(position: $0), floor: MasterSettings.floor) })
                Text(Format.gainOrOff(model.master.gain, floor: MasterSettings.floor)).font(.readout).foregroundStyle(Theme.secondary).frame(width: 58, alignment: .trailing)
            }
            Divider().overlay(Theme.stroke)
            HStack { Text("Equalizer").font(.label); Spacer(); Toggle("Equalizer", isOn: $model.sound.eq.enabled).toggleStyle(.switch).controlSize(.small).labelsHidden().tint(Theme.accent) }
            HStack { Text("Preset").font(.label); Spacer(); PresetPicker(title: "Preset", selection: model.activePresetID) { if let id = $0 { model.applyPreset(id) } }.frame(width: 160) }
            HStack { Text("Output").font(.label); Spacer(); Text(model.engineInfo.device?.name ?? model.systemDefaultDevice?.name ?? "None").font(.label).foregroundStyle(Theme.secondary).lineLimit(1) }
            Divider().overlay(Theme.stroke)
            HStack(spacing: 8) {
                Button("Open SONORA", action: openMain).buttonStyle(QuietButton(prominent: true))
                Button("Emergency Bypass") { model.emergencyBypass() }.buttonStyle(QuietButton(danger: true)).disabled(!model.isOn)
                Spacer()
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.buttonStyle(QuietButton()).help("Quit SONORA").accessibilityLabel("Quit SONORA")
            }
        }
        .padding(14).frame(width: 316).background(Theme.background).foregroundStyle(Theme.text).live()
    }
}
