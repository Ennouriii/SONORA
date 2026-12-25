//  DevicesView.swift — output devices, per-device profiles and automation rules.
import SwiftUI

struct DevicesView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Page("Devices") {
            EngineBanner()
            Panel(title: "Outputs", trailing: {
                Text("Send processed audio to").font(.label).foregroundStyle(Theme.secondary)
                Picker("Output", selection: $model.settings.outputUID) { Text("macOS default output").tag(String?.none); ForEach(model.devices) { Text($0.name).tag(String?.some($0.uid)) } }.labelsHidden().controlSize(.small).frame(width: 200)
            }) {
                ForEach(model.devices) { d in DeviceRow(device: d); if d.id != model.devices.last?.id { Divider().overlay(Theme.stroke) } }
                Text("SawTone never changes the output selected in macOS. Processing is stereo: on devices with more channels, the two main channels are used.").font(.caption11).foregroundStyle(Theme.tertiary)
            }
            Panel(title: "Saved device profiles", trailing: { Toggle("Load automatically", isOn: $model.settings.autoDeviceProfiles).toggleStyle(LitCheckbox()).font(.label) }) {
                if model.deviceProfiles.isEmpty { EmptyNote(title: "No profiles yet", text: "Set up the sound for a device, then choose Save Profile next to it. SawTone loads it again the next time the device is used.") }
                ForEach(model.deviceProfiles.sorted { $0.value.name < $1.value.name }, id: \.key) { key, p in ProfileRow(key: key, profile: p) }
            }
            AutomationPanel()
            EngineHealthPanel()
        }
    }
}

private struct ProfileRow: View {
    @Environment(AppModel.self) private var model
    let key: String, profile: DeviceProfile
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: DeviceTransport(rawValue: profile.transport)?.symbol ?? "hifispeaker").frame(width: 20).foregroundStyle(Theme.secondary)
            VStack(alignment: .leading, spacing: 1) { Text(profile.name).font(.label).foregroundStyle(Theme.text); Text("Saved \(profile.savedAt.formatted(date: .abbreviated, time: .shortened))\(model.loadedDeviceProfile == key ? " · in use" : "")").font(.caption11).foregroundStyle(Theme.tertiary) }
            Spacer()
            Toggle("Automatic", isOn: Binding(get: { profile.autoLoad }, set: { model.deviceProfiles[key]?.autoLoad = $0 })).toggleStyle(LitCheckbox()).font(.caption11)
            Button("Load") { model.loadDeviceProfile(key) }.buttonStyle(QuietButton())
            Button("Delete") { model.deviceProfiles[key] = nil }.buttonStyle(QuietButton())
        }
    }
}

private struct DeviceRow: View {
    @Environment(AppModel.self) private var model
    let device: OutputDevice
    var body: some View {
        let active = model.engineInfo.device?.uid == device.uid && model.engineInfo.state.isRunning, isDefault = model.systemDefaultDevice?.uid == device.uid
        HStack(spacing: 12) {
            Image(systemName: device.transport.symbol).font(.system(size: 16)).frame(width: 24).foregroundStyle(active ? Theme.accent : Theme.secondary)
            VStack(alignment: .leading, spacing: 2) { Text(device.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text); Text("\(device.transport.name) · \(String(format: "%g", device.sampleRate / 1000)) kHz · \(device.channels) channels" + headphones).font(.caption11).foregroundStyle(Theme.tertiary) }
            Spacer()
            if active { tag("In use", Theme.accent) }
            if isDefault { tag("macOS default", Theme.secondary) }
            Button(model.deviceProfiles[device.key] == nil ? "Save Profile" : "Update Profile") { model.saveDeviceProfile(for: device) }.buttonStyle(QuietButton()).help("Stores the current sound and output gain for this device")
        }.help(device.uid)
    }
    /// The correction that SawTone switches to on this output.
    private var headphones: String {
        guard let h = model.headphoneByOutput[device.key], h.enabled, let id = h.profileID, let name = model.headphones.first(where: { $0.id == id })?.name ?? HeadphoneDatabase.bundled.profile(id)?.name else { return "" }
        return " · corrected for " + name
    }
    private func tag(_ t: String, _ c: Color) -> some View { Text(t).font(.caption11).foregroundStyle(c).padding(.horizontal, 6).padding(.vertical, 2).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(c.opacity(0.5))) }
}

struct AutomationPanel: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Panel(title: "Automation", trailing: { Toggle("Enabled", isOn: $model.settings.automationEnabled).toggleStyle(LitCheckbox()).font(.label); addMenu }) {
            if model.rules.isEmpty { EmptyNote(title: "No rules", text: "Rules switch to a preset while their condition holds, then return to your previous sound.") }
            else { Text("The first matching rule wins. Move important rules up.").font(.caption11).foregroundStyle(Theme.tertiary) }
            ForEach(Array(model.rules.enumerated()), id: \.element.id) { i, r in row(i, r) }
        }
    }
    private var addMenu: some View {
        Menu("Add Rule") {
            Menu("When an app is running") { ForEach(running, id: \.0) { id, name in Button(name) { add(.appRunning(bundleID: id, name: name)) } } }
            Menu("When the output is") { ForEach(model.devices) { d in Button(d.name) { add(.outputDevice(uid: d.key, name: d.name)) } } }
            Menu("When the output type is") { ForEach(DeviceTransport.allCases) { t in Button(t.name) { add(.outputType(t)) } } }
        }.menuStyle(.button).buttonStyle(QuietButton()).fixedSize()
    }
    private func row(_ i: Int, _ r: AutomationRule) -> some View {
        HStack(spacing: 10) {
            Toggle("Enabled", isOn: Binding(get: { r.enabled }, set: { v in if let j = index(r) { model.rules[j].enabled = v } })).toggleStyle(LitSwitch()).controlSize(.mini)
            Text(r.summary).font(.label).foregroundStyle(Theme.text).lineLimit(1)
            if model.activeRule?.id == r.id { Text("Active").font(.caption11).foregroundStyle(Theme.accent) }
            Spacer()
            Text("Use").font(.label).foregroundStyle(Theme.secondary)
            PresetPicker(title: "Preset", selection: r.presetID) { id in if let id, let j = index(r) { model.rules[j].presetID = id } }.frame(width: 150)
            Button { model.rules.swapAt(i, i - 1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.plain).disabled(i == 0).accessibilityLabel("Move up")
            Button { model.rules.swapAt(i, i + 1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.plain).disabled(i == model.rules.count - 1).accessibilityLabel("Move down")
            Button { model.rules.removeAll { $0.id == r.id } } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(Theme.secondary).accessibilityLabel("Delete rule")
        }
    }
    private func index(_ r: AutomationRule) -> Int? { model.rules.firstIndex { $0.id == r.id } }
    private func add(_ t: AutomationRule.Trigger) { if let p = model.activePresetID ?? model.presets.first?.id { model.rules.append(.init(trigger: t, presetID: p)) } }
    private var running: [(String, String)] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }.compactMap { a in a.bundleIdentifier.map { ($0, a.localizedName ?? $0) } }.sorted { $0.1.lowercased() < $1.1.lowercased() }
    }
}
