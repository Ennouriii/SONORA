//  DebugSnapshots.swift — debug builds only: renders each screen to PNG for review.
//  SONORA_SNAPSHOTS=/output/folder SONORA.app/Contents/MacOS/SONORA
#if DEBUG
import SwiftUI

@MainActor enum DebugSnapshots {
    static func runIfRequested(_ delegate: AppDelegate) -> Bool {
        guard let folder = ProcessInfo.processInfo.environment["SONORA_SNAPSHOTS"] else { return false }
        Task {
            let model = delegate.model
            if let rock = model.presets.first(where: { $0.factoryKey == "rock" }) { model.applyPreset(rock.id) }
            let main = delegate.showMainWindow()
            await wait(4); save(main, folder, "main")
            for s in AppSection.allCases { let w = delegate.showStudio(s); await wait(s == .plugins ? 4 : 1.5); save(w, folder, "studio-\(s.rawValue)") }
            model.settings.appearance = .light; await wait(1.5); save(main, folder, "main-light")
            model.settings.appearance = .dark
            let menu = NSHostingView(rootView: AnyView(MenuBarView(openMain: {}).environment(model))); menu.frame.size = menu.fittingSize
            let w = NSWindow(contentRect: menu.frame, styleMask: [.borderless], backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.contentView = menu; w.orderFront(nil)
            await wait(1); save(w, folder, "menubar")
            NSApp.terminate(nil)
        }
        return true
    }
    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static func save(_ w: NSWindow, _ folder: String, _ name: String) {
        guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
    }
}
#endif
