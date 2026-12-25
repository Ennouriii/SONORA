//  DebugSnapshots.swift — debug builds only: renders each screen to PNG for review.
//  SAWTONE_SNAPSHOTS=/output/folder SawTone.app/Contents/MacOS/SawTone
#if DEBUG
import SwiftUI

/// Keeps its full size on the small screen of a virtual Mac.
final class UnboundWindow: NSWindow {
    override func constrainFrameRect(_ r: NSRect, to _: NSScreen?) -> NSRect { r }
    override var backingScaleFactor: CGFloat { 2 }      // sharp text in the pictures
}

@MainActor enum DebugSnapshots {
    static let folder = ProcessInfo.processInfo.environment["SAWTONE_SNAPSHOTS"]
    static func runIfRequested(_ delegate: AppDelegate) -> Bool {
        guard let folder else { return false }
        Task {
            let model = delegate.model
            if let rock = model.presets.first(where: { $0.factoryKey == "rock" }) { model.applyPreset(rock.id) }
            if let h = HeadphoneDatabase.bundled.models.first(where: { $0.name == "AKG K612 Pro" }) { model.sound.headphone = .init(enabled: true, profileID: h.id) }
            let main = delegate.showMainWindow(); main.setContentSize(CompactView.size)
            await wait(4); model.declineLatencyOffer(); await wait(3); save(main, folder, "main")
            model.settings.latencyAsked = []; await wait(1); save(main, folder, "main-latency-offer")
            for p in SoundPage.allCases { model.soundPage = p; let w = delegate.showStudio(.sound); await wait(1.5); save(w, folder, "studio-sound-\(p.rawValue)") }
            for s in AppSection.allCases where s != .sound { let w = delegate.showStudio(s); await wait(1.5); save(w, folder, "studio-\(s.rawValue)") }
            // A preset chosen while the equalizer page is on screen must move the faders.
            model.soundPage = .equalizer; model.resetEqualizer(); let eqw = delegate.showStudio(.sound); await wait(1.5); save(eqw, folder, "preset-faders-before")
            if let rock = model.presets.first(where: { $0.factoryKey == "rock" }) { model.applyPreset(rock.id) }
            await wait(1.5); save(eqw, folder, "preset-faders-after")
            // The list of models, moved the way a dragged scroll bar does, and as it opens from the small window.
            let page = delegate.showStudio(.headphones); await wait(1)
            if let list = longList(in: page.contentView), let rows = list.documentView {
                for (part, name) in [(0.6, "middle"), (1.0, "end")] { list.contentView.scroll(to: NSPoint(x: 0, y: (rows.frame.height - list.contentView.bounds.height) * part)); list.reflectScrolledClipView(list.contentView); await wait(1); save(page, folder, "headphones-\(name)") }
            } else { print("MEASURED no long list found") }
            let picker = UnboundWindow(contentRect: .init(x: 0, y: 0, width: 300, height: 340), styleMask: [.titled], backing: .buffered, defer: false); picker.isReleasedWhenClosed = false
            picker.contentView = NSHostingView(rootView: AnyView(HeadphoneList(startsInSearch: true).padding(10).background(Theme.panel).environment(model))); picker.makeKeyAndOrderFront(nil); await wait(1.5); save(picker, folder, "headphones-picker"); picker.orderOut(nil)
            model.settings.appearance = .light; main.makeKeyAndOrderFront(nil); await wait(1.5); save(main, folder, "main-light")
            model.settings.appearance = .dark
            // Lowest height, equalizer off, and the offer in the way it looks on a first start.
            model.sound.eq.enabled = false; let full = main.contentRect(forFrameRect: main.frame).size
            main.setContentSize(CompactView.minimum); await wait(1.5); save(main, folder, "main-low-eq-off")
            main.setContentSize(full); model.sound.eq.enabled = true; model.closeLatencyOutcome()
            let menu = NSHostingView(rootView: AnyView(MenuBarView(openMain: {}).environment(model))); menu.frame.size = menu.fittingSize
            let w = NSWindow(contentRect: menu.frame, styleMask: [.borderless], backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.contentView = menu; w.orderFront(nil)
            await wait(1); save(w, folder, "menubar")
            w.orderOut(nil)
            AboutPanel.show(); await wait(1); if let about = NSApp.keyWindow, about !== main { save(about, folder, "about"); about.close() }
            await cpu(main, "small window"); model.soundPage = .equalizer; await cpu(delegate.showStudio(.sound), "Studio equalizer"); model.soundPage = .levels; await cpu(delegate.showStudio(.sound), "Studio levels")
            // The short test, as the offer in the small window starts it.
            main.makeKeyAndOrderFront(nil); let offered = model.latencyOffer != nil, asked = Date(); model.measureLatency(quick: true)
            await wait(6); save(main, folder, "main-latency-test")
            while model.isMeasuring, Date().timeIntervalSince(asked) < 90 { await wait(0.5) }
            print("MEASURED quick latency test: offered \(offered), \(Int(Date().timeIntervalSince(asked))) s, \(model.latency.outcome ?? "no outcome")")
            await wait(2); save(main, folder, "main-latency-outcome"); model.closeLatencyOutcome()
            // The whole latency test, started as the button does.
            model.measureLatency(); let began = Date()
            while model.isMeasuring, Date().timeIntervalSince(began) < 170 { await wait(0.5) }
            print("MEASURED latency test in the app: \(Int(Date().timeIntervalSince(began))) s, best \(model.latency.report?.best.map { "\($0.setup.route.rawValue) \($0.setup.frames), \(String(format: "%.1f", $0.delayMs)) ms" } ?? "none"), problem \(model.latency.problem ?? "none")")
            let sheet = NSHostingView(rootView: AnyView(LatencyView().environment(model))); sheet.frame.size = sheet.fittingSize
            w.setContentSize(sheet.frame.size); w.contentView = sheet; w.orderFront(nil); await wait(1); save(w, folder, "latency"); w.orderOut(nil)
            if let r = model.latency.report, let b = r.everyday ?? r.best { model.use(b, on: r.deviceUID) }; let settings = delegate.showStudio(.settings); await wait(3); save(settings, folder, "settings-tuned")
            let i = model.engineInfo
            print("MEASURED after choosing it: \(i.state), route \(i.route.rawValue), \(i.bufferFrames) frames, shows \(String(format: "%.1f", i.addedMs)) ms added")
            try? model.latency.report?.text.write(toFile: folder + "/latency-report.txt", atomically: true, encoding: .utf8)
            fflush(stdout)
            NSApp.terminate(nil)
        }
        return true
    }
    private static func longList(in v: NSView?) -> NSScrollView? {
        if let s = v as? NSScrollView, (s.documentView?.frame.height ?? 0) > 20_000 { return s }
        for w in v?.subviews ?? [] { if let s = longList(in: w) { return s } }
        return nil
    }
    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static func cpu(_ w: NSWindow, _ name: String) async {
        w.makeKeyAndOrderFront(nil); await wait(4)
        let a = CPUTime.process(), t = CPUTime.threads(); await wait(6)
        let b = CPUTime.process(), u = CPUTime.threads()
        print("MEASURED debug build, \(name) open: \(String(format: "%.1f", (b - a) / 6 * 100)) % CPU, of that main thread \(String(format: "%.1f", (u.main - t.main) / 6 * 100)) %, audio \(String(format: "%.1f", (u.audio - t.audio) / 6 * 100)) %")
    }
    /// The whole window with its buttons, twice as large as on this screen, for the README.
    private static func save(_ w: NSWindow, _ folder: String, _ name: String) {
        guard let content = w.contentView else { return }
        let v = content.superview ?? content, size = v.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = size; v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
    }
}
#endif
