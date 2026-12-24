//  TapPlan.swift — decides which applications get their own tap.
import CoreAudio
import Foundation

/// The complete capture layout. Applications left at their defaults share the global tap; one that has
/// its own volume, mute or profile gets a dedicated tap and is excluded from the global one.
struct TapPlan: Equatable {
    struct App: Equatable { var key: String; var source: Int; var processes: [AudioObjectID] }
    var excluded: [AudioObjectID] = []          // never captured: macOS plays these natively
    var apps: [App] = []
    var only: [AudioObjectID]?                  // capture nothing but these processes (latency test)
    var globalExclusions: [AudioObjectID] { Array(Set(excluded + apps.flatMap(\.processes))).sorted() }
    func globalTarget(own: AudioObjectID) -> ProcessTap.Target { only.map { .only($0) } ?? .everythingExcept([own] + globalExclusions) }
    /// Everything that is captured at all, by whichever tap.
    func guardTarget(own: AudioObjectID) -> ProcessTap.Target { only.map { .only($0) } ?? .everythingExcept([own] + excluded.sorted()) }
    /// Plans with the same shape can be applied to running taps without rebuilding the device.
    func sameShape(as other: TapPlan) -> Bool { apps.map(\.key) == other.apps.map(\.key) && apps.map(\.source) == other.apps.map(\.source) }
}

/// Source 0 is the global tap. An application keeps its slot for the whole session so that moving its
/// slider back to 100 % does not cause a second rebuild.
struct TapPlanner {
    private(set) var slots: [String: Int] = [:]
    static let capacity = Int(SN_MAX_SOURCES) - 1

    mutating func plan(apps: [AudioApp], settings: [String: AppMixSettings]) -> TapPlan {
        var plan = TapPlan()
        for app in apps.sorted(by: { $0.id < $1.id }) {
            let s = settings[app.id]
            if s?.processing == .excluded { plan.excluded += app.processes; continue }
            guard !(s?.isDefault ?? true) || slots[app.id] != nil else { continue }
            guard let slot = slot(for: app.id) else { continue }
            plan.apps.append(.init(key: app.id, source: slot, processes: app.processes))
        }
        plan.excluded.sort()
        return plan
    }
    private mutating func slot(for key: String) -> Int? {
        if let s = slots[key] { return s }
        guard let free = (1...Self.capacity).first(where: { !slots.values.contains($0) }) else { return nil }
        slots[key] = free
        return free
    }
}
