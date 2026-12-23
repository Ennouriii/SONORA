import AVFoundation
import AppKit
import CoreAudio
import XCTest
@testable import SONORA

/// Real audio, real HAL: `afplay` plays a tone, SONORA captures and processes it, and the result is
/// recorded from the loopback side of the output device. Needs BlackHole 2ch as the default output and
/// the system-audio permission, so it runs only with SONORA_E2E=1 (see scripts/ci-audio.sh).
final class SystemAudioTests: XCTestCase {
    private var engine: SystemAudioEngine!
    private var players: [Process] = []
    private let rate = 48000.0

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SONORA_E2E"] == "1", "needs a loopback device")
        XCTAssertEqual(OutputDevice.systemDefault()?.name, "BlackHole 2ch")
        engine = SystemAudioEngine()
    }
    override func tearDown() { engine?.stopNow(); engine = nil; players.forEach { $0.terminate() }; players = [] }

    // MARK: Tools

    private func tone(_ f: Double, _ amp: Double, seconds: Double = 40, silence: Double = 0) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tone-\(f)-\(amp)-\(silence).wav")
        let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!, n = Int(rate * seconds), b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!; b.frameLength = AVAudioFrameCount(n)
        for i in 0..<n { let v = Double(i) < silence * rate ? Float(0) : Float(amp * sin(2 * .pi * f * Double(i) / rate)); b.floatChannelData![0][i] = v; b.floatChannelData![1][i] = v }
        try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true]).write(from: b)
        return url
    }
    @discardableResult private func play(_ url: URL) throws -> Process { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); p.arguments = [url.path]; try p.run(); players.append(p); return p }

    /// Records what actually arrives at the output device.
    private func record(_ seconds: Double) throws -> [Float] { try capture(seconds).samples }
    /// Also returns the device's sample time of the first sample, so recordings can be compared on one clock.
    private func capture(_ seconds: Double) throws -> (samples: [Float], start: Double) {
        final class Box { var data: [Float] = [], first: Double?; let lock = NSLock() }
        let device = try XCTUnwrap(OutputDevice.systemDefault()), box = Box(); var proc: AudioDeviceIOProcID?
        XCTAssertEqual(AudioDeviceCreateIOProcIDWithBlock(&proc, device.id, nil) { _, input, time, _, _ in
            let b = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)); guard let d = b.first, let p = d.mData?.assumingMemoryBound(to: Float.self) else { return }
            let n = Int(d.mDataByteSize) / 4, ch = Int(d.mNumberChannels); box.lock.lock(); if box.first == nil { box.first = time.pointee.mSampleTime }; for i in stride(from: 0, to: n, by: ch) { box.data.append(p[i]) }; box.lock.unlock()
        }, noErr)
        AudioDeviceStart(device.id, proc); Thread.sleep(forTimeInterval: seconds + 0.3); AudioDeviceStop(device.id, proc); AudioDeviceDestroyIOProcID(device.id, proc!)
        box.lock.lock(); defer { box.lock.unlock() }; let keep = min(Int(seconds * rate), box.data.count); return (Array(box.data.suffix(keep)), (box.first ?? 0) + Double(box.data.count - keep))
    }
    private func measure(_ f: Double, seconds: Double = 1) throws -> Double { level(try record(seconds), f, reference: 1, from: 0) }
    private func wait(_ what: String, _ timeout: Double = 10, _ condition: () -> Bool) { let end = Date().addingTimeInterval(timeout); while !condition(), Date() < end { Thread.sleep(forTimeInterval: 0.02) }; XCTAssertTrue(condition(), "timed out: \(what); state \(engine.currentInfo())") }
    private func startActive(_ options: SystemAudioEngine.Options = .init(), plan: TapPlan = .init()) { engine.start(options, plan: plan); wait("engine active") { engine.currentInfo().state == .active }; Thread.sleep(forTimeInterval: 0.4) }
    private func apply(_ s: SoundProfile = .init(), master: MasterSettings = .init(limiter: .init(enabled: false)), bypass: Bool = false, sources: [KernelParameters.Source] = []) { var p = KernelParameters.build(sound: s, master: master, bypass: bypass, headphone: nil, sources: sources); sn_kernel_set_params(engine.kernel, &p) }
    private func processes(_ p: Process) -> [AudioObjectID] { wait("afplay visible") { AudioProcess.object(for: p.processIdentifier) != nil }; return [AudioProcess.object(for: p.processIdentifier)!] }
    private func eq(_ gain: Double, band: Int = 5) -> SoundProfile { var s = SoundProfile(); s.eq.update(band, channel: .left) { $0.gain = gain }; return s }

    // MARK: Tests

    func test1_EqualizerChangesWhatReachesTheDevice() throws {
        try play(tone(1000, 0.05)); Thread.sleep(forTimeInterval: 1); let native = try measure(1000); XCTAssertEqual(native, -26.02, accuracy: 0.3, "loopback sanity")
        apply(); startActive(); XCTAssertEqual(try measure(1000), native, accuracy: 0.1, "flat: exactly one copy of the signal, so the original is muted")
        apply(eq(12)); Thread.sleep(forTimeInterval: 0.3); let up = try measure(1000); XCTAssertEqual(up - native, 12, accuracy: 0.1)
        apply(eq(-18)); Thread.sleep(forTimeInterval: 0.3); let down = try measure(1000); XCTAssertEqual(down - native, -18, accuracy: 0.1)
        apply(eq(12), bypass: true); Thread.sleep(forTimeInterval: 0.3); XCTAssertEqual(try measure(1000), native, accuracy: 0.1, "processing bypass")
        apply(eq(12), master: .init(muted: true)); Thread.sleep(forTimeInterval: 0.3); XCTAssertLessThan(try measure(1000), -100, "mute")
        print("MEASURED system audio: native \(native) dB, +12 dB band -> \(up - native), -18 dB band -> \(down - native)")
        engine.stopNow(); Thread.sleep(forTimeInterval: 0.3); XCTAssertEqual(try measure(1000), native, accuracy: 0.1, "native playback returns after stop")
    }
    func test2_NoGapsWhileRunning() throws {
        func cpuTime() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
        try play(tone(440, 0.1, seconds: 60)); apply(); startActive(); let before = engine.stats(), c0 = cpuTime(), t0 = Date(); Thread.sleep(forTimeInterval: 20); let cpu = (cpuTime() - c0) / Date().timeIntervalSince(t0) * 100
        let x = try record(20), after = engine.stats()
        var worst: Float = 0, silent = 0, run = 0; for i in 2..<x.count { worst = max(worst, abs(x[i] - 2 * x[i - 1] + x[i - 2])); run = abs(x[i]) < 1e-5 ? run + 1 : 0; silent = max(silent, run) }
        XCTAssertEqual(Double(x.count), 20 * rate, accuracy: 1); XCTAssertLessThan(worst, 0.004, "discontinuity in the output"); XCTAssertLessThan(silent, 32, "dropout"); XCTAssertEqual(after.discontinuities, before.discontinuities)
        print("MEASURED stability: 40 s run, 20 s recorded, largest second difference \(worst), dropouts \(after.discontinuities - before.discontinuities), overruns \(after.overruns - before.overruns), audio thread load \(String(format: "%.2f", after.load * 100)) %, whole-process CPU \(String(format: "%.2f", cpu)) %")
    }
    func test3_PerApplicationVolumeAndExclusion() throws {
        let a = try play(tone(700, 0.05)), b = try play(tone(3000, 0.05)); let pa = processes(a), pb = processes(b); Thread.sleep(forTimeInterval: 0.5); let na = try measure(700), nb = try measure(3000)
        var mix = AppMixSettings(name: "a", gain: -12); let source = { KernelParameters.Source(index: 1, settings: mix, preset: nil) }
        apply(sources: [source()]); startActive(plan: TapPlan(apps: [.init(key: "a", source: 1, processes: pa)])); XCTAssertEqual(try measure(700) - na, -12, accuracy: 0.15); XCTAssertEqual(try measure(3000), nb, accuracy: 0.15, "the other app is unaffected")
        mix.muted = true; apply(sources: [source()]); Thread.sleep(forTimeInterval: 0.3); XCTAssertLessThan(try measure(700), -90); XCTAssertEqual(try measure(3000), nb, accuracy: 0.15)
        // Exclude b on a running engine: it must play natively, untouched by a strong EQ.
        apply(eq(-20, band: 7), sources: [source()]); engine.update(plan: TapPlan(excluded: pb, apps: [.init(key: "a", source: 1, processes: pa)])); Thread.sleep(forTimeInterval: 1); XCTAssertEqual(try measure(3000), nb, accuracy: 0.15, "excluded app"); XCTAssertEqual(engine.currentInfo().restarts, 0, "tap was updated live")
    }
    func test4_OwnPresetPerApplication() throws {
        let a = try play(tone(1000, 0.05)); let pa = processes(a); Thread.sleep(forTimeInterval: 0.5); let n = try measure(1000)
        apply(eq(12), sources: [.init(index: 1, settings: .init(name: "a", processing: .preset), preset: Preset(name: "p", eq: EQSettings(gains: [0, 0, 0, 0, 0, -9, 0, 0, 0, 0])))]); startActive(plan: TapPlan(apps: [.init(key: "a", source: 1, processes: pa)])); XCTAssertEqual(try measure(1000) - n, -9, accuracy: 0.15)
    }
    func test5_ListensBeforeTakingOver() throws {
        apply(); engine.start(.init(), plan: .init()); wait("listening") { engine.currentInfo().state == .listening }; Thread.sleep(forTimeInterval: 1); XCTAssertEqual(engine.currentInfo().state, .listening, "silence must not trigger the takeover")
        try play(tone(1000, 0.05)); wait("active") { engine.currentInfo().state == .active }
    }
    func test6_WatchdogRecoversFromStalledIO() throws {
        try play(tone(1000, 0.05)); apply(); startActive(); let n = try measure(1000), t = Date(); engine.simulateStall(); wait("restart") { engine.currentInfo().restarts > 0 && engine.currentInfo().state == .active }
        print("MEASURED watchdog recovery: \(String(format: "%.2f", Date().timeIntervalSince(t))) s"); Thread.sleep(forTimeInterval: 0.5); XCTAssertEqual(try measure(1000), n, accuracy: 0.15)
    }
    func test7_FollowsTheDefaultOutputDevice() throws {
        let blackHole = try XCTUnwrap(OutputDevice.systemDefault()), other = try XCTUnwrap(OutputDevice.all().first { $0.uid != blackHole.uid })
        func setDefault(_ d: OutputDevice) { AudioObject.system.set(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, d.id) }
        defer { setDefault(blackHole) }
        try play(tone(1000, 0.05)); apply(); startActive(); setDefault(other); wait("switch to \(other.name)") { engine.currentInfo().device?.uid == other.uid && engine.currentInfo().state == .active }; XCTAssertEqual(engine.currentInfo().sampleRate, other.sampleRate)
        setDefault(blackHole); wait("switch back") { engine.currentInfo().device?.uid == blackHole.uid && engine.currentInfo().state == .active }; Thread.sleep(forTimeInterval: 0.5); XCTAssertEqual(try measure(1000), -26.02, accuracy: 0.3)
    }
    func test8_SampleRateChange() throws {
        let d = try XCTUnwrap(OutputDevice.systemDefault()), o = AudioObject(id: d.id); defer { o.set(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, Float64(48000)); Thread.sleep(forTimeInterval: 0.5) }
        try play(tone(1000, 0.05)); apply(); startActive(); o.set(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, Float64(96000)); wait("96 kHz") { engine.currentInfo().sampleRate == 96000 && engine.currentInfo().state == .active }
    }
    func test9_RepeatedStartStop() throws {
        try play(tone(1000, 0.05)); apply(); for _ in 0..<8 { startActive(); engine.stopNow(); XCTAssertEqual(engine.currentInfo().state, .off) }
        Thread.sleep(forTimeInterval: 0.3); XCTAssertEqual(try measure(1000), -26.02, accuracy: 0.3); XCTAssertTrue(OutputDevice.all().allSatisfy { !$0.uid.hasPrefix(AggregateDevice.uidPrefix) })
    }
    /// One click per second, recorded on the device's own clock without and then with SONORA. The clicks move by exactly the added delay.
    func testA_AddedLatency() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clicks.wav"), fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!, b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(rate * 60))!; b.frameLength = b.frameCapacity
        for i in 0..<Int(b.frameLength) { let v: Float = i % 48000 == 24000 ? 0.5 : 0; b.floatChannelData![0][i] = v; b.floatChannelData![1][i] = v }
        try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true]).write(from: b)
        func phase() throws -> Double { let r = try capture(2.5), i = try XCTUnwrap(r.samples.indices.max { abs(r.samples[$0]) < abs(r.samples[$1]) }); XCTAssertGreaterThan(abs(r.samples[i]), 0.3, "click found"); return (r.start + Double(i)).truncatingRemainder(dividingBy: rate) }
        for frames in [128, 512] {
            apply(master: .init()); let p = try play(url); Thread.sleep(forTimeInterval: 1.5); let native = try phase(); startActive(.init(outputUID: nil, bufferFrames: frames)); Thread.sleep(forTimeInterval: 1); let processed = try phase(), info = engine.currentInfo()
            let added = (processed - native + rate).truncatingRemainder(dividingBy: rate) / rate * 1000
            print("MEASURED added latency: \(frames)-frame buffer (\(info.bufferFrames) used): \(String(format: "%.2f", added)) ms measured, \(String(format: "%.2f", info.latencyMs)) ms shown in the app"); XCTAssertLessThan(added, 80); XCTAssertEqual(info.bufferFrames, frames)
            engine.stopNow(); p.terminate(); p.waitUntilExit()
        }
    }
    func testB_AudioUnitHosting() throws {
        try play(tone(1000, 0.05)); apply(); startActive(); let n = try measure(1000)
        let d = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_LowPassFilter, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0), ready = expectation(description: "load"); var unit: AVAudioUnit?
        AVAudioUnit.instantiate(with: d) { u, _ in unit = u; ready.fulfill() }; wait(for: [ready], timeout: 10); let au = try XCTUnwrap(unit).audioUnit; var status: OSStatus = 0
        var node: OpaquePointer? = try XCTUnwrap(sn_plugin_node_create(au, engine.currentInfo().sampleRate, 4096, &status)); AudioUnitSetParameter(au, kLowPassParam_CutoffFrequency, kAudioUnitScope_Global, 0, 100, 0)
        let chain = withUnsafePointer(to: &node) { sn_plugin_chain_create($0, 1) }, installed = expectation(description: "installed"); engine.setInsert(sn_plugin_chain_render, UnsafeMutableRawPointer(chain)) { installed.fulfill() }; wait(for: [installed], timeout: 3); Thread.sleep(forTimeInterval: 0.4)
        XCTAssertLessThan(try measure(1000) - n, -20, "the plugin's low-pass must be audible"); XCTAssertEqual(sn_plugin_node_take_error(node), noErr)
        sn_plugin_node_set_bypass(node, true); Thread.sleep(forTimeInterval: 0.2); XCTAssertEqual(try measure(1000), n, accuracy: 0.15, "plugin bypass")
        let gone = expectation(description: "removed"); engine.setInsert(nil, nil) { gone.fulfill() }; wait(for: [gone], timeout: 3); sn_plugin_chain_destroy(chain); sn_plugin_node_destroy(node); Thread.sleep(forTimeInterval: 0.3); XCTAssertEqual(try measure(1000), n, accuracy: 0.15)
    }

    // MARK: The packaged app (SONORA_APP points at the .app taken from the DMG)

    private func launchPackagedApp(_ change: (inout Configuration) -> Void) throws -> Process {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["SONORA_APP"], "SONORA_APP is not set"), folder = FileManager.default.temporaryDirectory.appendingPathComponent("packaged-\(UUID().uuidString)")
        var c = Configuration(); c.sound = eq(12); c.master.limiter.enabled = false; change(&c); ConfigurationStore(folder: folder).saveNow(c)
        let p = Process(), env = ProcessInfo.processInfo.environment; p.executableURL = URL(fileURLWithPath: path + "/Contents/MacOS/SONORA")
        p.environment = ["HOME": env["HOME"] ?? "", "USER": env["USER"] ?? "", "TMPDIR": env["TMPDIR"] ?? "", "PATH": "/usr/bin:/bin", "SONORA_DATA_DIR": folder.path]; try p.run(); players.append(p); return p
    }
    private func waitForLevel(_ target: Double, _ what: String, timeout: Double = 15) throws { let end = Date().addingTimeInterval(timeout); var last = 0.0; repeat { last = try measure(1000, seconds: 0.5) } while abs(last - target) > 0.2 && Date() < end; XCTAssertEqual(last, target, accuracy: 0.2, what) }
    private func shell(_ tool: String, _ args: [String]) throws -> String { let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; p.standardOutput = o; try p.run(); let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    private func cpuPercent(_ pid: Int32, over seconds: Double) throws -> Double {
        func time() throws -> Double { try shell("/bin/ps", ["-o", "cputime=", "-p", "\(pid)"]).split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) } }
        let a = try time(); Thread.sleep(forTimeInterval: seconds); return (try time() - a) / seconds * 100
    }

    func testC_PackagedAppProcessesQuitsAndSurvivesACrash() throws {
        try play(tone(1000, 0.05, seconds: 120)); Thread.sleep(forTimeInterval: 1); let native = try measure(1000)
        var app = try launchPackagedApp { $0.settings.startMinimized = true }; try waitForLevel(native + 12, "the packaged app applies its saved EQ"); Thread.sleep(forTimeInterval: 2)
        let background = try cpuPercent(app.processIdentifier, over: 10), memory = (Double(try shell("/bin/ps", ["-o", "rss=", "-p", "\(app.processIdentifier)"])) ?? 0) / 1024
        let t = Date(); XCTAssertTrue(try XCTUnwrap(NSRunningApplication(processIdentifier: app.processIdentifier)).terminate()); while app.isRunning, Date().timeIntervalSince(t) < 6 { Thread.sleep(forTimeInterval: 0.05) }; XCTAssertFalse(app.isRunning, "quits promptly"); let quit = Date().timeIntervalSince(t)
        try waitForLevel(native, "native playback returns after quitting", timeout: 5)
        app = try launchPackagedApp { _ in }; try waitForLevel(native + 12, "second launch"); Thread.sleep(forTimeInterval: 2); let window = try cpuPercent(app.processIdentifier, over: 10)
        kill(app.processIdentifier, SIGKILL); app.waitUntilExit(); try waitForLevel(native, "native playback returns after a crash", timeout: 5)
        print("MEASURED packaged app: CPU \(String(format: "%.1f", background)) % in the background, \(String(format: "%.1f", window)) % with the main window open, \(String(format: "%.0f", memory)) MB, quit in \(String(format: "%.2f", quit)) s")
    }
}
