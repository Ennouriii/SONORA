//  AutomationRule.swift — rules plus a pure resolver, so conflicts have exactly one outcome.
import Foundation

struct AutomationRule: Codable, Hashable, Identifiable {
    enum Trigger: Codable, Hashable {
        case appRunning(bundleID: String, name: String)
        case outputDevice(uid: String, name: String)
        case outputType(DeviceTransport)
    }
    var id = UUID()
    var enabled = true
    var trigger: Trigger
    var presetID: UUID

    var summary: String {
        switch trigger {
        case .appRunning(_, let name): "\(name) is running"
        case .outputDevice(_, let name): "Output is \(name)"
        case .outputType(let t): "Output is \(t.phrase)"
        }
    }
}

struct AutomationContext: Equatable {
    var runningApps: Set<String> = []
    var outputKey: String?
    var outputTransport: DeviceTransport?
}

enum AutomationResolver {
    /// The first enabled, matching rule in list order wins. Users reorder the list to set priority,
    /// so two matching rules can never fight over the sound.
    static func winner(_ rules: [AutomationRule], in context: AutomationContext, presets: Set<UUID>) -> AutomationRule? {
        rules.first { $0.enabled && presets.contains($0.presetID) && matches($0.trigger, context) }
    }
    static func matches(_ trigger: AutomationRule.Trigger, _ c: AutomationContext) -> Bool {
        switch trigger {
        case .appRunning(let id, _): c.runningApps.contains(id)
        case .outputDevice(let uid, _): c.outputKey == uid
        case .outputType(let t): c.outputTransport == t
        }
    }
}
