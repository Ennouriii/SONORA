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
            model.settings.appearance = .light; main.makeKeyAndOrderFront(nil); await wait(1.5); save(main, folder, "main-light")
            model.settings.appearance = .dark
            let menu = NSHostingView(rootView: AnyView(MenuBarView(openMain: {}).environment(model))); menu.frame.size = menu.fittingSize
            let w = NSWindow(contentRect: menu.frame, styleMask: [.borderless], backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.contentView = menu; w.orderFront(nil)
            await wait(1); save(w, folder, "menubar")
            // Made-up numbers, only to look at the layout.
            let sample = [LatencyResult(setup: .init(route: .mix, frames: 512), usedFrames: 512, heardMs: 24.1, compared: 1, seconds: 3), LatencyResult(setup: .init(route: .split, frames: 32), usedFrames: 32, heardMs: 5.2, gaps: 3, compared: 1, seconds: 3), LatencyResult(setup: .init(route: .stream, frames: 32), problem: "The output is an aggregate device."), LatencyResult(setup: .init(route: .split, frames: 64), usedFrames: 64, heardMs: 7.2, heardMin: 7.2, heardMax: 7.2, compared: 1, seconds: 12)]
            model.latency = .init(report: .init(results: sample, best: sample[3], deviceName: "Sample Output"))
            let sheet = NSHostingView(rootView: AnyView(LatencyView().environment(model))); sheet.frame.size = sheet.fittingSize
            w.setContentSize(sheet.frame.size); w.contentView = sheet; await wait(1); save(w, folder, "latency")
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
