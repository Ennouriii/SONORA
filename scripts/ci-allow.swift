// Answers the system-audio permission dialog with Allow, like a user. For disposable CI machines only.
// Usage: ci-allow <name for the log>
import AppKit
guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" else { print("ci-allow: refuses to run outside CI"); exit(1) }
let what = CommandLine.arguments.dropFirst().first ?? "the app"
struct Dialog { var owner: String, pid: pid_t, frame: CGRect }
func windows() -> [Dialog] {
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { w in
        guard let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { return nil }
        return Dialog(owner: w[kCGWindowOwnerName as String] as? String ?? "?", pid: w[kCGWindowOwnerPID as String] as? pid_t ?? 0, frame: r)
    }
}
func dialog() -> Dialog? { windows().first { ["UserNotificationCenter", "universalAccessAuthWarn", "CoreServicesUIAgent", "tccd"].contains($0.owner) && $0.frame.width > 200 && $0.frame.height > 120 } }
func waitFor(_ seconds: Double, _ condition: () -> Bool) -> Bool { let end = Date().addingTimeInterval(seconds); while !condition() { if Date() > end { return false }; usleep(100_000) }; return true }
func press(_ e: AXUIElement, _ depth: Int = 0) -> Bool {
    func value(_ k: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil }
    let names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { value($0) as? String }
    if value(kAXRoleAttribute) as? String == kAXButtonRole, names.contains("Allow") { return AXUIElementPerformAction(e, kAXPressAction as CFString) == .success }
    guard depth < 12 else { return false }
    for c in value(kAXChildrenAttribute) as? [AXUIElement] ?? [] where press(c, depth + 1) { return true }
    return false
}
guard waitFor(15, { dialog() != nil }), let d = dialog() else {
    print("MEASURED permission, \(what): macOS did not ask. Windows: \(windows().map { "\($0.owner) \(Int($0.frame.width))x\(Int($0.frame.height))" }.joined(separator: ", "))"); exit(0)
}
sleep(1)
var how = "accessibility"
_ = press(AXUIElementCreateApplication(d.pid))
if !waitFor(2, { dialog() == nil }) {
    how = "mouse"
    let at = CGPoint(x: d.frame.minX + d.frame.width * 0.729, y: d.frame.minY + d.frame.height * 0.898)
    for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap); usleep(150_000) }
}
print("MEASURED permission, \(what): macOS asked (\(d.owner), \(Int(d.frame.width))x\(Int(d.frame.height))), answered with Allow by \(how): \(waitFor(4, { dialog() == nil }) ? "dialog closed" : "dialog still open"), accessibility trusted \(AXIsProcessTrusted())")
