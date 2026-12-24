//  SawToneApp.swift — entry point. Windows are AppKit-managed so SawTone can start and keep running without them.
import SwiftUI

@main
struct SawToneApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene {
        MenuBarExtra { MenuBarView(openMain: { delegate.showMainWindow() }).environment(delegate.model) } label: { MenuBarLabel(model: delegate.model) }
            .menuBarExtraStyle(.window)
            .commands { SawToneCommands(delegate: delegate) }
    }
}

private struct MenuBarLabel: View {
    let model: AppModel
    var body: some View { Image(systemName: "slider.vertical.3").opacity(model.isOn && !model.bypass ? 1 : 0.4).accessibilityLabel("SawTone") }
}

private struct SawToneCommands: Commands {
    let delegate: AppDelegate
    var body: some Commands {
        let model = delegate.model
        CommandGroup(replacing: .appInfo) {
            Button("About SawTone") { AboutPanel.show() }
            Button("Check for Updates…") { NSWorkspace.shared.open(Website.latest) }
        }
        CommandGroup(replacing: .newItem) {
            Button("Save as Preset…") { SavePresetPrompt.run(model) }.keyboardShortcut("s")
            Button("Import Presets…") { model.importPresets() }.keyboardShortcut("o")
        }
        CommandGroup(replacing: .help) {
            Button("SawTone Help") { NSWorkspace.shared.open(Website.help) }
            Button("Report a Problem…") { NSWorkspace.shared.open(Website.report) }
        }
        CommandGroup(replacing: .appSettings) { Button("Settings…") { delegate.showStudio(.settings) }.keyboardShortcut(",") }
        CommandMenu("Sound") {
            Button(model.isOn ? "Turn SawTone Off" : "Turn SawTone On") { model.isOn.toggle() }.keyboardShortcut("p", modifiers: [.command, .shift])
            Button(model.bypass ? "Resume Processing" : "Compare Original") { model.bypass.toggle() }.keyboardShortcut("b")
            Button(model.master.muted ? "Unmute" : "Mute") { model.master.muted.toggle() }.keyboardShortcut("m", modifiers: [.command, .shift])
            Divider()
            Button("Emergency Bypass") { model.emergencyBypass() }.keyboardShortcut(.escape, modifiers: [.command, .shift])
        }
        CommandMenu("Studio") {
            Button("Main Window") { delegate.showMainWindow() }.keyboardShortcut("0")
            Divider()
            ForEach(Array(AppSection.allCases.enumerated()), id: \.element) { i, s in
                Button(s.title) { delegate.showStudio(s) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = AppModel()
    private var main: NSWindow?
    private var studio: NSWindow?
    /// Unit tests load into the app; they must not start capturing the developer's audio.
    static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil

    func applicationDidFinishLaunching(_: Notification) {
        guard !Self.isTesting else { return }
        if model.settings.menuBarOnly { NSApp.setActivationPolicy(.accessory) }
        PreviousApp.offerToQuit()
        model.start()
        #if DEBUG
        if DebugSnapshots.runIfRequested(self) { return }
        #endif
        if !model.settings.startMinimized { showMainWindow() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows: Bool) -> Bool { if !hasVisibleWindows { showMainWindow() }; return true }
    func applicationWillTerminate(_: Notification) {
        guard !Self.isTesting else { return }
        // Core Audio's own cleanup at exit would wait behind an unanswered permission dialog. Everything is saved, and
        // macOS removes the taps together with the process.
        if !model.shutdown() { _exit(0) }
    }

    @discardableResult func showMainWindow() -> NSWindow {
        let w = main ?? makeWindow("SawTone", CompactView.size, minimum: CompactView.minimum, autosave: "Main")
        main = w
        present(w) { AnyView(CompactView(openStudio: { [weak self] s in self?.showStudio(s) }).environment(model)) }
        return w
    }
    @discardableResult func showStudio(_ section: AppSection) -> NSWindow {
        model.section = section
        let w = studio ?? makeWindow("SawTone Studio", .init(width: 1180, height: 780), minimum: .init(width: 1040, height: 700), autosave: "Studio")
        studio = w
        present(w) { AnyView(StudioView().environment(model)) }
        return w
    }

    private func makeWindow(_ title: String, _ size: CGSize, minimum: CGSize, autosave: String) -> NSWindow {
        let area = NSRect(origin: .zero, size: size), style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        #if DEBUG
        let w = DebugSnapshots.folder == nil ? NSWindow(contentRect: area, styleMask: style, backing: .buffered, defer: false) : UnboundWindow(contentRect: area, styleMask: style, backing: .buffered, defer: false)
        #else
        let w = NSWindow(contentRect: area, styleMask: style, backing: .buffered, defer: false)
        #endif
        w.title = title; w.titleVisibility = .hidden; w.titlebarAppearsTransparent = true; w.isReleasedWhenClosed = false
        w.delegate = self; w.contentMinSize = minimum; w.center(); w.setFrameAutosaveName(autosave)
        // A frame remembered from an earlier version can be smaller than the content is now.
        let now = w.contentRect(forFrameRect: w.frame).size
        if now.width < minimum.width || now.height < minimum.height { let top = w.frame.maxY; w.setContentSize(.init(width: max(now.width, minimum.width), height: max(now.height, minimum.height))); w.setFrameTopLeftPoint(.init(x: w.frame.minX, y: top)) }
        return w
    }
    /// Content exists only while the window is open. The window's own minimum size applies, so SwiftUI need not keep
    /// measuring the content to find one.
    private func present(_ w: NSWindow, _ content: () -> AnyView) {
        if !(w.contentView is NSHostingView<AnyView>) { let h = NSHostingView(rootView: content()); h.sizingOptions = []; w.contentView = h }
        w.makeKeyAndOrderFront(nil); NSApp.activate()
        DispatchQueue.main.async { w.makeFirstResponder(nil) }      // otherwise the first number field starts in edit mode
    }
    func windowWillClose(_ n: Notification) { let w = n.object as? NSWindow; DispatchQueue.main.async { w?.contentView = NSView() } }
}
