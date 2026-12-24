//  SystemIntegration.swift — global shortcuts, login item, notifications.
import AppKit
import Carbon.HIToolbox
import ServiceManagement
import UserNotifications

enum ShortcutAction: String, CaseIterable, Identifiable {
    case toggleEngine, toggleEqualizer, toggleBypass, mute, volumeUp, volumeDown, nextPreset, previousPreset, emergencyBypass
    var id: String { rawValue }
    var name: String {
        switch self {
        case .toggleEngine: "Turn SawTone on or off"; case .toggleEqualizer: "Turn the equalizer on or off"; case .toggleBypass: "Compare with original sound"; case .mute: "Mute"
        case .volumeUp: "Output gain up"; case .volumeDown: "Output gain down"; case .nextPreset: "Next preset"; case .previousPreset: "Previous preset"; case .emergencyBypass: "Emergency bypass"
        }
    }
    var number: UInt32 { UInt32(Self.allCases.firstIndex(of: self)! + 1) }
}

/// System-wide hot keys through Carbon, which needs no Accessibility permission.
@MainActor final class HotKeys {
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private static var perform: ((ShortcutAction) -> Void)?

    init(_ perform: @escaping (ShortcutAction) -> Void) {
        Self.perform = perform
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let n = id.id
            DispatchQueue.main.async { MainActor.assumeIsolated { if let a = ShortcutAction.allCases.first(where: { $0.number == n }) { HotKeys.perform?(a) } } }
            return noErr
        }, 1, &spec, nil, &handler)
    }
    /// Returns the actions whose combination another app already owns.
    @discardableResult func register(_ shortcuts: [String: AppSettings.Shortcut]) -> [ShortcutAction] {
        refs.forEach { UnregisterEventHotKey($0) }; refs = []
        var refused: [ShortcutAction] = []
        for a in ShortcutAction.allCases {
            guard let s = shortcuts[a.rawValue] else { continue }
            var ref: EventHotKeyRef?
            if RegisterEventHotKey(s.keyCode, s.modifiers, EventHotKeyID(signature: 0x53415754, id: a.number), GetApplicationEventTarget(), 0, &ref) == noErr, let ref { refs.append(ref) } else { refused.append(a) }
        }
        return refused
    }
}

extension AppSettings.Shortcut {
    init?(event: NSEvent) {
        let m = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard !m.isDisjoint(with: [.command, .option, .control]) else { return nil }
        var carbon = 0, text = ""
        if m.contains(.control) { carbon |= controlKey; text += "⌃" }
        if m.contains(.option) { carbon |= optionKey; text += "⌥" }
        if m.contains(.shift) { carbon |= shiftKey; text += "⇧" }
        if m.contains(.command) { carbon |= cmdKey; text += "⌘" }
        let special: [UInt16: String] = [126: "↑", 125: "↓", 123: "←", 124: "→", 49: "Space", 36: "↩", 48: "⇥", 51: "⌫"]
        text += special[event.keyCode] ?? (event.charactersIgnoringModifiers ?? "?").uppercased()
        self.init(keyCode: UInt32(event.keyCode), modifiers: UInt32(carbon), label: text)
    }
}

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) throws { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
}

enum Notifier {
    static func requestPermission(_ done: @escaping @MainActor (Bool) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { ok, _ in DispatchQueue.main.async { MainActor.assumeIsolated { done(ok) } } }
    }
    static func post(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent(); c.title = title; c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "sawtone.status", content: c, trigger: nil))
    }
}
