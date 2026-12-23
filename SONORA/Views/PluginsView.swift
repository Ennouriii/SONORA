//  PluginsView.swift
import SwiftUI

struct PluginsView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    var body: some View {
        let host = model.plugins
        Page(title: "Audio Unit Plugins", actions: { Button(host.isScanning ? "Scanning…" : "Rescan") { host.scan() }.buttonStyle(QuietButton()).disabled(host.isScanning) }) {
            if let n = host.safeModeNotice { Panel { HStack { Text(n).font(.label).foregroundStyle(Theme.text); Spacer(); Button("OK") { host.dismissNotice() }.buttonStyle(QuietButton()) } } }
            Panel("Active chain") {
                if host.loaded.isEmpty { EmptyNote(title: "No plugins loaded", text: "Add an effect from the list below. Plugins run after the equalizer and effects, and before headphone correction.") }
                ForEach(Array(host.loaded.enumerated()), id: \.element.id) { i, p in row(host, i, p) }
            }
            Panel(title: "Installed effects", trailing: { TextField("Search", text: $search).textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 180) }) {
                let list = host.available.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.manufacturer.localizedCaseInsensitiveContains(search) }
                if list.isEmpty { Text(host.isScanning ? "Looking for Audio Units…" : "No matching Audio Unit effects.").font(.label).foregroundStyle(Theme.secondary) }
                LazyVStack(spacing: 0) { ForEach(list) { p in
                    HStack { Text(p.name).font(.label).foregroundStyle(Theme.text); Text(p.manufacturer).font(.caption11).foregroundStyle(Theme.tertiary); Spacer(); Text(p.isV3 ? "AUv3" : "AUv2").font(.caption11).foregroundStyle(Theme.tertiary); Button("Add") { host.add(p) }.buttonStyle(QuietButton()).disabled(host.loaded.count >= PluginHost.maximum) }.padding(.vertical, 4)
                } }
            }
        }.onAppear { if host.available.isEmpty { host.scan() } }
    }
    private func row(_ host: PluginHost, _ i: Int, _ p: PluginHost.Loaded) -> some View {
        HStack(spacing: 10) {
            LampToggle(isOn: Binding(get: { !p.record.bypassed }, set: { host.setBypass(p.id, !$0) }), label: "\(p.record.name) enabled").disabled(p.status != .ready)
            VStack(alignment: .leading, spacing: 1) { Text(p.record.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text); status(p) }
            Spacer()
            Button("Settings") { host.openEditor(p.id) }.buttonStyle(QuietButton()).disabled(p.status != .ready)
            Button { host.move(p.id, by: -1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.plain).disabled(i == 0).accessibilityLabel("Move up")
            Button { host.move(p.id, by: 1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.plain).disabled(i == host.loaded.count - 1).accessibilityLabel("Move down")
            Button { host.remove(p.id) } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(Theme.secondary).accessibilityLabel("Remove \(p.record.name)")
        }
    }
    @ViewBuilder private func status(_ p: PluginHost.Loaded) -> some View {
        switch p.status {
        case .loading: Text("Loading…").font(.caption11).foregroundStyle(Theme.tertiary)
        case .ready: Text(p.record.manufacturer + (p.latencyMs > 0.05 ? String(format: " · %.1f ms latency", p.latencyMs) : "")).font(.caption11).foregroundStyle(Theme.tertiary)
        case .failed(let why): Text(why).font(.caption11).foregroundStyle(Theme.danger)
        }
    }
}
