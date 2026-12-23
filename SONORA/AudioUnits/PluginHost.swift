//  PluginHost.swift — discovers, loads, orders and persists Audio Unit effects.
import AppKit
import AVFoundation
import CoreAudioKit
import Observation

/// Lives on the engine queue. Owns kernel-side nodes and the active chain.
private final class PluginRack: @unchecked Sendable {
    var nodes: [UUID: OpaquePointer] = [:]
    var chain: OpaquePointer?
    func latency(_ order: [UUID], bypassed: Set<UUID>) -> Double { order.compactMap { nodes[$0] }.reduce(0) { $0 + sn_plugin_node_latency($1) } }
}

struct AvailablePlugin: Identifiable, Hashable {
    let id: String
    let name: String, manufacturer: String, version: String
    let isV3: Bool
    let description: AudioComponentDescription
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

@MainActor @Observable
final class PluginHost {
    struct Loaded: Identifiable {
        enum Status: Equatable { case loading, ready, failed(String) }
        var record: PluginRecord
        var status = Status.loading
        var unit: AVAudioUnit?
        var latencyMs = 0.0
        var id: UUID { record.id }
    }
    private(set) var available: [AvailablePlugin] = []
    private(set) var loaded: [Loaded] = []
    private(set) var isScanning = false
    /// Set when the previous launch ended while a plugin was loading.
    private(set) var safeModeNotice: String?
    static let maximum = 8

    @ObservationIgnored private let engine: SystemAudioEngine
    @ObservationIgnored private let rack = PluginRack()
    @ObservationIgnored private var windows: [UUID: NSWindow] = [:]
    @ObservationIgnored var onRecordsChanged: (([PluginRecord]) -> Void)?
    private static let crashKey = "PluginLoadInProgress"

    init(engine: SystemAudioEngine) {
        self.engine = engine
        let rack = rack
        engine.onPrepare = { rate in for node in rack.nodes.values { _ = sn_plugin_node_prepare(node, rate, 4096) } }
    }

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        DispatchQueue.global(qos: .userInitiated).async {
            let manager = AVAudioUnitComponentManager.shared()
            var found: [AvailablePlugin] = []
            for type in [kAudioUnitType_Effect, kAudioUnitType_MusicEffect] {
                for c in manager.components(matching: AudioComponentDescription(componentType: type, componentSubType: 0, componentManufacturer: 0, componentFlags: 0, componentFlagsMask: 0)) {
                    let d = c.audioComponentDescription
                    found.append(.init(id: "\(d.componentType)-\(d.componentSubType)-\(d.componentManufacturer)", name: c.name, manufacturer: c.manufacturerName, version: c.versionString,
                                       isV3: d.componentFlags & AudioComponentFlags.isV3AudioUnit.rawValue != 0, description: d))
                }
            }
            let list = Array(Set(found)).sorted { ($0.manufacturer.lowercased(), $0.name.lowercased()) < ($1.manufacturer.lowercased(), $1.name.lowercased()) }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.available = list; self.isScanning = false } }
        }
    }

    /// Reloads the saved chain. If a plugin took the app down last time, everything starts bypassed.
    func restore(_ records: [PluginRecord]) {
        var records = records
        if let culprit = UserDefaults.standard.string(forKey: Self.crashKey) {
            UserDefaults.standard.removeObject(forKey: Self.crashKey)
            safeModeNotice = "SONORA quit unexpectedly while loading “\(culprit)”. That plugin was removed from the chain."
            records.removeAll { $0.name == culprit }
            onRecordsChanged?(records)
        }
        for r in records { load(r) }
    }

    func add(_ p: AvailablePlugin) {
        guard loaded.count < Self.maximum else { return }
        load(PluginRecord(name: p.name, manufacturer: p.manufacturer, type: p.description.componentType, subType: p.description.componentSubType, manufacturerCode: p.description.componentManufacturer))
    }

    private func load(_ record: PluginRecord) {
        loaded.append(Loaded(record: record))
        let id = record.id
        UserDefaults.standard.set(record.name, forKey: Self.crashKey)
        let d = AudioComponentDescription(componentType: record.type, componentSubType: record.subType, componentManufacturer: record.manufacturerCode, componentFlags: 0, componentFlagsMask: 0)
        // Out of process where the plugin supports it, so its crashes stay its own.
        AVAudioUnit.instantiate(with: d, options: .loadOutOfProcess) { unit, error in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let i = self.loaded.firstIndex(where: { $0.id == id }) else { UserDefaults.standard.removeObject(forKey: Self.crashKey); return }
                guard let unit else {
                    UserDefaults.standard.removeObject(forKey: Self.crashKey)
                    self.loaded[i].status = .failed(error.map { "macOS could not load it: \($0.localizedDescription)" } ?? "The plugin is not installed."); return
                }
                if let data = record.state, let state = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] { unit.auAudioUnit.fullState = state }
                self.loaded[i].unit = unit
                self.install(id, unit, bypassed: record.bypassed)
            } }
        }
    }

    private func install(_ id: UUID, _ unit: AVAudioUnit, bypassed: Bool) {
        let rack = rack, au = unit.audioUnit
        engine.perform { kernel in
            var status: OSStatus = noErr
            let node = sn_plugin_node_create(au, sn_kernel_sample_rate(kernel), 4096, &status)
            if let node { rack.nodes[id] = node; sn_plugin_node_set_bypass(node, bypassed) }
            let latency = node.map { sn_plugin_node_latency($0) * 1000 } ?? 0
            DispatchQueue.main.async { MainActor.assumeIsolated {
                UserDefaults.standard.removeObject(forKey: Self.crashKey)
                guard let i = self.loaded.firstIndex(where: { $0.id == id }) else { return }
                if node == nil { self.loaded[i].status = .failed("It does not support stereo 32-bit audio at this sample rate (\(status.fourCC))."); self.loaded[i].unit = nil }
                else { self.loaded[i].status = .ready; self.loaded[i].latencyMs = latency; self.rebuild() }
                self.persist()
            } }
        }
    }

    /// Publishes the current order to the audio thread; `retire` is destroyed once it is no longer in use.
    private func rebuild(retire: Loaded? = nil) {
        let order = loaded.filter { $0.status == .ready }.map(\.id), rack = rack, engine = engine, retiredID = retire?.id, keepAlive = retire?.unit
        engine.perform { _ in
            var nodes = order.compactMap { rack.nodes[$0] as OpaquePointer? }
            let next = nodes.isEmpty ? nil : nodes.withUnsafeMutableBufferPointer { sn_plugin_chain_create(UnsafePointer($0.baseAddress!), Int32($0.count)) }
            let previous = rack.chain
            rack.chain = next
            engine.setInsertLatency(rack.latency(order, bypassed: []))
            engine.setInsert(next == nil ? nil : sn_plugin_chain_render, next.map { UnsafeMutableRawPointer($0) }) {
                if let previous { sn_plugin_chain_destroy(previous) }
                if let retiredID, let node = rack.nodes.removeValue(forKey: retiredID) { sn_plugin_node_destroy(node) }
                withExtendedLifetime(keepAlive) {}
            }
        }
    }

    func remove(_ id: UUID) {
        guard let i = loaded.firstIndex(where: { $0.id == id }) else { return }
        windows.removeValue(forKey: id)?.close()
        let gone = loaded.remove(at: i)
        rebuild(retire: gone); persist()
    }
    func move(_ id: UUID, by offset: Int) {
        guard let i = loaded.firstIndex(where: { $0.id == id }), loaded.indices.contains(i + offset) else { return }
        loaded.swapAt(i, i + offset); rebuild(); persist()
    }
    func setBypass(_ id: UUID, _ bypass: Bool) {
        guard let i = loaded.firstIndex(where: { $0.id == id }) else { return }
        loaded[i].record.bypassed = bypass
        let rack = rack
        engine.perform { _ in if let n = rack.nodes[id] { sn_plugin_node_set_bypass(n, bypass) } }
        persist()
    }

    func openEditor(_ id: UUID) {
        if let w = windows[id] { w.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        guard let p = loaded.first(where: { $0.id == id }), let unit = p.unit else { return }
        unit.auAudioUnit.requestViewController { controller in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                let vc: NSViewController
                if let controller { vc = controller } else { let g = AUGenericViewController(); g.auAudioUnit = unit.auAudioUnit; vc = g }
                let w = NSWindow(contentViewController: vc)
                w.title = p.record.name; w.isReleasedWhenClosed = false; w.styleMask = [.titled, .closable, .resizable]
                w.center(); w.makeKeyAndOrderFront(nil); NSApp.activate()
                self.windows[id] = w
            } }
        }
    }

    /// Captures plugin settings; called before saving the configuration.
    func capturedRecords() -> [PluginRecord] {
        loaded.map { p in
            var r = p.record
            if let state = p.unit?.auAudioUnit.fullState, let data = try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0) { r.state = data }
            return r
        }
    }
    private func persist() { onRecordsChanged?(capturedRecords()) }
    func dismissNotice() { safeModeNotice = nil }
}
