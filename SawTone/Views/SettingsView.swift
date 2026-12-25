//  SettingsView.swift
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var confirmReset = false
    @State private var showsLatency = false
    var body: some View {
        Page("Settings") { about; general; audio; shortcuts; configuration; privacy }
            .sheet(isPresented: $showsLatency) { LatencyView() }
            .confirmationDialog("Reset SawTone to its original settings?", isPresented: $confirmReset) { Button("Reset", role: .destructive) { model.resetApplication() } } message: { Text("Your presets, device profiles and rules are removed. A backup is saved first.") }
    }
    private var about: some View {
        Panel(title: "SawTone \(Website.version)", trailing: {
            Button("Licenses") { AboutPanel.show() }.buttonStyle(QuietButton())
            Button("Website") { NSWorkspace.shared.open(Website.project) }.buttonStyle(QuietButton())
            Button("Check for Updates…") { NSWorkspace.shared.open(Website.latest) }.buttonStyle(QuietButton()).help("Opens the download page in your browser")
        }) {
            Text("SawTone has no network features, so it cannot look for updates itself. The button opens the download page, which shows the latest version. Free to use and to learn from, not for sale.").font(.caption11).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var general: some View {
        @Bindable var model = model
        return Panel("General") {
            SwitchRow(title: "Open at login", isOn: Binding(get: { launchAtLogin }, set: { on in
                do { try LoginItem.set(on) } catch { model.message = .init(title: "The login item could not be changed", body: error.localizedDescription + " Move SawTone to the Applications folder and try again.") }
                launchAtLogin = LoginItem.isEnabled
            }))
            SwitchRow(title: "Start in the background", detail: "Opens only the menu bar item at launch.", isOn: $model.settings.startMinimized)
            SwitchRow(title: "Menu bar only", detail: "Hides SawTone from the Dock.", isOn: $model.settings.menuBarOnly)
            SwitchRow(title: "Notifications", detail: "When a device profile or automation rule changes the sound, or processing stops.", isOn: $model.settings.notifications)
            SettingRow(title: "Appearance") { Picker("Appearance", selection: $model.settings.appearance) { Text("Dark").tag(AppSettings.Appearance.dark); Text("Light").tag(AppSettings.Appearance.light); Text("System").tag(AppSettings.Appearance.system) }.pickerStyle(.segmented).labelsHidden().frame(width: 200) }
            SettingRow(title: "Preset at launch") { PresetPicker(title: "Preset at launch", selection: model.settings.defaultPresetID, none: "Last used sound") { model.settings.defaultPresetID = $0 }.frame(width: 200, alignment: .trailing) }
        }
    }
    private var audio: some View {
        @Bindable var model = model
        return Panel("Audio") {
            SettingRow(title: "Buffer size", detail: "Smaller buffers reduce latency and need more CPU. Increase it if you hear crackling.") { Picker("Buffer size", selection: $model.settings.bufferFrames) { ForEach(AppSettings.bufferSizes, id: \.self) { Text(bufferLabel($0)).tag($0) } }.labelsHidden().frame(width: 200, alignment: .trailing) }
            latency
            SettingRow(title: "Processing quality", detail: "High updates filters more often while you move controls and makes the limiter catch peaks between samples.") { Picker("Processing quality", selection: $model.settings.quality) { Text("Efficient").tag(AppSettings.Quality.efficient); Text("Standard").tag(AppSettings.Quality.standard); Text("High").tag(AppSettings.Quality.high) }.labelsHidden().frame(width: 200, alignment: .trailing) }
            SwitchRow(title: "Low CPU mode", detail: "Uses a larger buffer, slower meters and a smaller spectrum, and turns ambience off.", isOn: $model.settings.lowCPU)
        }
    }
    @ViewBuilder private var latency: some View {
        let i = model.engineInfo, tuned = i.device.flatMap { model.settings.latencySetups[$0.uid] }
        SettingRow(title: "Latency", detail: latencyDetail(i, tuned)) {
            HStack(spacing: 6) {
                if tuned != nil, let uid = i.device?.uid { Button("Use Standard") { model.forgetMeasuredSetup(uid) }.buttonStyle(QuietButton()) }
                Button("Measure Latency…") { showsLatency = true }.buttonStyle(QuietButton())
            }
        }
    }
    private func latencyDetail(_ i: SystemAudioEngine.Info, _ tuned: LatencySetup?) -> String {
        let now = i.state.isRunning ? "SawTone adds \(String(format: "%.1f", i.addedMs)) ms. " : ""
        guard let d = i.device, let tuned else { return now + "Finds the fastest setup that runs cleanly on the current output." }
        if model.settings.lowCPU { return now + "The measured setup for \(d.name) is not used in Low CPU mode." }
        if tuned.route != i.route, let why = i.routeProblem { return now + "The measured setup for \(d.name) cannot be used now: \(why)" }
        return now + "Measured setup for \(d.name): \(tuned.route.title.lowercased()), \(i.relief > 1 ? "buffer raised to \(i.bufferFrames) frames after dropouts" : "\(tuned.frames) frames"). It replaces the buffer size above."
    }
    private func bufferLabel(_ n: Int) -> String { "\(n) frames (\(String(format: "%.1f", Double(n) / model.engineInfo.sampleRate * 1000)) ms)" }
    private var shortcuts: some View {
        Panel("Global shortcuts") {
            ForEach(ShortcutAction.allCases) { a in
                SettingRow(title: a.name, detail: model.refusedShortcuts.contains(a) ? "Another app already uses this combination." : nil) { ShortcutRecorder(shortcut: Binding(get: { model.settings.shortcuts[a.rawValue] }, set: { model.settings.shortcuts[a.rawValue] = $0 })) }
            }
        }
    }
    private var configuration: some View {
        Panel("Configuration") {
            HStack {
                Button("Back Up…") { model.backupConfiguration() }.buttonStyle(QuietButton())
                Button("Restore…") { model.restoreConfiguration() }.buttonStyle(QuietButton())
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.store.file]) }.buttonStyle(QuietButton())
                Spacer()
                Button("Reset SawTone…") { confirmReset = true }.buttonStyle(QuietButton(danger: true))
            }
            Text("Everything is stored on this Mac in ~/Library/Application Support/SawTone. A backup is made before a reset, a restore or a format upgrade.").font(.caption11).foregroundStyle(Theme.tertiary)
        }
    }
    private var privacy: some View {
        Panel("Privacy") { Text("macOS asks for permission to record system audio because an equalizer has to receive the sound other apps make in order to change it. SawTone processes it in memory and plays it immediately. It does not save audio, has no network features, and collects no data.").font(.label).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true) }
    }
}

struct ShortcutRecorder: View {
    @Binding var shortcut: AppSettings.Shortcut?
    @State private var monitor: Any?
    var body: some View {
        HStack(spacing: 6) {
            Button(monitor != nil ? "Press keys…" : shortcut?.label ?? "Record") { if monitor == nil { begin() } else { end() } }.buttonStyle(QuietButton(prominent: monitor != nil))
            if shortcut != nil { Button { shortcut = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.tertiary) }.buttonStyle(.plain).accessibilityLabel("Remove shortcut") }
        }.onDisappear(perform: end)
    }
    private func begin() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { end() } else if let s = AppSettings.Shortcut(event: e) { shortcut = s; end() } else { NSSound.beep() }
            return nil
        }
    }
    private func end() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
}
