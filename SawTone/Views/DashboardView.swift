//  DashboardView.swift — engine status, master output and the active sound at a glance.
import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Page("Dashboard") {
            EngineBanner()
            HStack(alignment: .top, spacing: 14) { MasterPanel(); ChannelPanel().frame(width: 330) }.fixedSize(horizontal: false, vertical: true)
            Panel(title: "Current sound", trailing: { PresetPicker(title: "Preset", selection: model.activePresetID) { if let id = $0 { model.applyPreset(id) } }.frame(width: 180) }) {
                ResponseGraph(showSpectrum: model.settings.analyzer.enabled, interactive: false).frame(height: 128).clipShape(RoundedRectangle(cornerRadius: 6))
                HStack(spacing: 18) {
                    fact("Profile", model.activeProfileDescription)
                    fact("Effects", model.sound.effects.activeNames.isEmpty ? "None" : model.sound.effects.activeNames.joined(separator: ", "))
                    fact("Headphone correction", model.sound.headphone.enabled ? model.selectedHeadphone?.name ?? "None" : "Off")
                    Spacer()
                    Button("Open Equalizer") { model.section = .equalizer }.buttonStyle(QuietButton())
                }
            }
            EngineHealthPanel()
        }
    }
    private func fact(_ a: String, _ b: String) -> some View { VStack(alignment: .leading, spacing: 2) { Text(a).font(.caption11).foregroundStyle(Theme.tertiary); Text(b).font(.label).foregroundStyle(Theme.text).lineLimit(1) } }
}

struct EngineBanner: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        let i = model.engineInfo
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Button { model.isOn.toggle() } label: {
                    Image(systemName: "power").font(.system(size: 18, weight: .semibold)).foregroundStyle(model.isOn ? Theme.onAccent : Theme.secondary).frame(width: 44, height: 44)
                        .background(model.isOn ? Theme.accent : Theme.raised, in: Circle()).overlay(Circle().strokeBorder(Theme.stroke))
                }.buttonStyle(.plain).accessibilityLabel(model.isOn ? "Turn SawTone off" : "Turn SawTone on")
                VStack(alignment: .leading, spacing: 3) { Text(EngineText.title(i.shown, bypass: model.bypass)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text); Text(EngineText.detail(i)).font(.label).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true) }
                Spacer()
                Button(model.bypass ? "Resume Processing" : "Compare Original") { model.bypass.toggle() }.buttonStyle(QuietButton(prominent: model.bypass)).disabled(!model.isOn).help("Hear the audio without EQ and effects")
                Button("Emergency Bypass") { model.emergencyBypass() }.buttonStyle(QuietButton(danger: true)).disabled(!model.isOn).help("Disconnect SawTone immediately and let macOS play audio directly")
            }
            if i.permissionSuspect { PermissionNote() }
        }
        .padding(14).background(Theme.panel, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(i.permissionSuspect ? Theme.accent : Theme.stroke.opacity(0.6)))
    }
}

struct PermissionNote: View {
    static func openSettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) }
    var body: some View {
        HStack(spacing: 10) {
            Text("Something is playing, but macOS is not passing any sound to SawTone. Allow SawTone under System Audio Recording, then come back here. If this message stays, quit and reopen SawTone. Until then you hear your audio unprocessed. Nothing is recorded or saved.").font(.label).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Open Privacy Settings") { Self.openSettings() }.buttonStyle(QuietButton(prominent: true))
        }
    }
}

enum EngineText {
    static func title(_ s: SystemAudioEngine.State, bypass: Bool) -> String {
        switch s {
        case .off: "SawTone is off"; case .starting: "Starting…"; case .listening: "Ready"; case .active: bypass ? "Playing original sound" : "Processing system audio"
        case .recovering: "Reconnecting…"; case .failed: "Processing stopped"
        }
    }
    /// `device: false` where the device's name is already next to it.
    static func detail(_ i: SystemAudioEngine.Info, device: Bool = true) -> String {
        switch i.shown {
        case .off: "macOS is playing audio directly."
        case .starting: i.slowStart ? "If macOS asks, allow SawTone to record system audio." : "Connecting to the output device."
        case .listening: "Processing begins with the next sound\(i.device.map { " on \($0.name)" } ?? "")."
        case .active: "\(device ? (i.device?.name ?? "Output") + " · " : "")\(String(format: "%g", i.sampleRate / 1000)) kHz · \(i.bufferFrames) frames · \(String(format: "%.0f", i.latencyMs)) ms total latency"
        case .recovering(let why), .failed(let why): why
        }
    }
}

struct MasterPanel: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Panel(title: "Output", trailing: {
            if model.meters.isClipping { Button("Clipped") { model.meters.resetClip() }.buttonStyle(QuietButton(danger: true)).help("The signal went over full scale with the limiter off") }
            LiveText(label: "Limiter") { m in
                let r = m.meters.limiterReduction
                return r > 0.1 ? (String(format: "Limiting −%.1f dB", r), Ink.accent) : ("Limiter idle", Ink.tertiary)
            }.frame(width: 120)
        }) {
            VStack(spacing: 5) { LevelMeter(.output, 0); LevelMeter(.output, 1); MeterScale() }
            HStack(spacing: 10) {
                Button { model.master.muted.toggle() } label: { Image(systemName: model.master.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 16, height: 14) }.buttonStyle(QuietButton(prominent: model.master.muted)).accessibilityLabel(model.master.muted ? "Unmute" : "Mute")
                HorizontalSlider(value: $model.master.gain, range: MasterSettings.floor...model.master.maximum, reset: 0, label: "Output gain", format: Format.db)
                NumberField(value: model.master.gain, range: MasterSettings.floor...model.master.maximum, step: 0.5, width: 72, label: "Output gain", format: { Format.gainOrOff($0, floor: MasterSettings.floor) }) { model.master.gain = $0 }
            }
            HStack {
                Text("SawTone’s own gain. The macOS volume keys keep working separately.").font(.caption11).foregroundStyle(Theme.tertiary)
                Spacer()
                Toggle("Allow boost to +12 dB", isOn: Binding(get: { model.master.allowBoost }, set: { model.master.allowBoost = $0; if !$0 { model.master.gain = min(model.master.gain, 0) } })).toggleStyle(LitCheckbox()).font(.caption11)
            }
        }
    }
}

struct ChannelPanel: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        let ch = model.sound.channels
        Panel(title: "Channels", trailing: { Toggle("Link", isOn: Binding(get: { ch.linked }, set: { model.sound.channels.linked = $0; if $0 { model.sound.channels.rightGain = model.sound.channels.leftGain } })).toggleStyle(LitCheckbox()).font(.caption11) }) {
            ParameterSlider(label: "Left", value: gain(.left), range: ChannelSettings.gainRange, step: 0.5, labelWidth: 48, format: Format.db)
            ParameterSlider(label: "Right", value: gain(.right), range: ChannelSettings.gainRange, step: 0.5, labelWidth: 48, format: Format.db)
            ParameterSlider(label: "Balance", value: $model.sound.channels.balance, range: -1...1, step: 0.05, percent: true, labelWidth: 48, format: Self.balance)
            HStack { Text("Listen to").font(.label).foregroundStyle(Theme.secondary)
                Picker("Listen to", selection: $model.sound.channels.monitor) { Text("Stereo").tag(ChannelSettings.Monitor.stereo); Text("Left").tag(ChannelSettings.Monitor.left); Text("Right").tag(ChannelSettings.Monitor.right) }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                Toggle("Mono", isOn: $model.sound.channels.mono).toggleStyle(LitCheckbox()).font(.label) }
        }
    }
    private func gain(_ c: StereoChannel) -> Binding<Double> { Binding(get: { c == .left ? model.sound.channels.leftGain : model.sound.channels.rightGain }, set: { model.sound.channels.setGain($0, for: c) }) }
    static func balance(_ b: Double) -> String { abs(b) < 0.005 ? "Center" : String(format: "%.0f %% %@", abs(b) * 100, b < 0 ? "L" : "R") }
}

struct EngineHealthPanel: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let i = model.engineInfo
        Panel("Engine") {
            HStack(alignment: .top, spacing: 0) {
                cell("Audio thread load", "of the time available") { String(format: "%.1f %%", $0.meters.stats.load * 100) }
                cell("SawTone CPU", "of one core") { String(format: "%.0f %%", $0.meters.processCPU) }
                cell("Latency", "\(String(format: "%.1f", i.addedMs)) ms from SawTone") { $0.engineInfo.state.isRunning ? String(format: "%.1f ms", $0.engineInfo.latencyMs) : "–" }
                cell("Dropouts", "since launch") { let s = $0.meters.stats; return "\(s.discontinuities + s.overruns)" }
                cell("Reconnects", "since launch") { "\($0.engineInfo.restarts)" }
            }
        }
    }
    private func cell(_ t: String, _ note: String, _ value: @escaping @MainActor (AppModel) -> String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(t).font(.caption11).foregroundStyle(Theme.tertiary)
            LiveText(label: t, font: .monospacedDigitSystemFont(ofSize: 15, weight: .medium), alignment: .left, interval: 0.5) { (value($0), Ink.text) }
            Text(note).font(.caption11).foregroundStyle(Theme.tertiary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
