import AVFoundation
import AppKit
import CoreAudio
import XCTest
@testable import SONORA

/// Listens to several processes at once through macOS audio taps, on one clock. Nothing has to be installed.
private final class Listener {
    private final class Store { var data: [[Float]]; var on = false; let lock = NSLock(); init(_ n: Int) { data = Array(repeating: [], count: n) } }
    private let taps: [ProcessTap], device: AggregateDevice, store: Store
    private var proc: AudioDeviceIOProcID?
    let rate: Double

    init(_ processes: [AudioObjectID]) throws {
        taps = try processes.map { try ProcessTap(.only([$0]), mute: .unmuted, name: "SONORA test listener") }
        device = try AggregateDevice(output: try XCTUnwrap(OutputDevice.systemDefault()), taps: taps, drift: true)
        rate = device.sampleRate; store = Store(processes.count)
        let first = device.hardwareInputStreams, store = store
        XCTAssertEqual(AudioDeviceCreateIOProcIDWithBlock(&proc, device.id, nil) { _, input, _, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            store.lock.lock(); defer { store.lock.unlock() }
            guard store.on else { return }
            for t in store.data.indices where first + t < buffers.count {
                let b = buffers[first + t], channels = max(1, Int(b.mNumberChannels)), n = Int(b.mDataByteSize) / 4 / channels
                guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { store.data[t].append(contentsOf: repeatElement(0, count: n)); continue }
                for i in 0..<n { store.data[t].append(p[i * channels]) }
            }
        }, noErr)
        device.disableHardwareInputs(for: proc!)
        XCTAssertEqual(AudioDeviceStart(device.id, proc), noErr); Thread.sleep(forTimeInterval: 0.3)
    }
    deinit { AudioDeviceStop(device.id, proc); if let proc { AudioDeviceDestroyIOProcID(device.id, proc) } }

    func record(_ seconds: Double) -> [[Float]] {
        store.lock.lock(); store.data = store.data.map { _ in [] }; store.on = true; store.lock.unlock()
        Thread.sleep(forTimeInterval: seconds)
        store.lock.lock(); defer { store.lock.unlock() }; store.on = false; return store.data
    }
    /// Level of one frequency per process, in dBFS.
    func levels(_ f: Double, _ seconds: Double = 0.8) -> [Double] { record(seconds).map { level($0, f, rate: rate, reference: 1, from: 0) } }
}

/// End-to-end tests on the Mac's normal output device: `afplay` plays, SONORA captures, processes and plays back.
/// They need the system-audio permission, so they run only with SONORA_E2E=1 (see scripts/ci-audio.sh).
final class SystemAudioTests: XCTestCase {
    private var engine: SystemAudioEngine!
    private var players: [Process] = []
    private let rate = 48000.0

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SONORA_E2E"] == "1", "needs the system-audio permission")
        continueAfterFailure = false; engine = SystemAudioEngine()
    }
    override func tearDown() { engine?.stopNow(); engine = nil; players.forEach { $0.terminate() }; players = [] }

    // MARK: Tools

    private func file(_ name: String, seconds: Double, _ value: (Int) -> Float) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name), fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let n = Int(rate * seconds), b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!; b.frameLength = AVAudioFrameCount(n)
        for i in 0..<n { let v = value(i); b.floatChannelData![0][i] = v; b.floatChannelData![1][i] = v }
        try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true]).write(from: b)
        return url
    }
    private func tone(_ f: Double, _ amp: Double = 0.05, seconds: Double = 60) throws -> URL { try file("tone-\(f)-\(seconds).wav", seconds: seconds) { Float(amp * sin(2 * .pi * f * Double($0) / 48000)) } }
    /// Starts playback and returns the player's audio object once Core Audio knows it.
    @discardableResult private func play(_ url: URL) throws -> AudioObjectID {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); p.arguments = [url.path]; try p.run(); players.append(p)
        wait("afplay visible") { AudioProcess.object(for: p.processIdentifier) != nil }; Thread.sleep(forTimeInterval: 0.5); return AudioProcess.object(for: p.processIdentifier)!
    }
    private func own() throws -> AudioObjectID { try XCTUnwrap(AudioProcess.object(for: getpid())) }
    private func wait(_ what: String, _ timeout: Double = 10, _ condition: () -> Bool) { let end = Date().addingTimeInterval(timeout); while !condition(), Date() < end { Thread.sleep(forTimeInterval: 0.02) }; XCTAssertTrue(condition(), "timed out: \(what); state \(engine.currentInfo())") }
    private func startActive(_ options: SystemAudioEngine.Options = .init(), plan: TapPlan = .init()) { engine.start(options, plan: plan); wait("engine active") { engine.currentInfo().state == .active }; Thread.sleep(forTimeInterval: 0.4) }
    private func apply(_ s: SoundProfile = .init(), master: MasterSettings = .init(limiter: .init(enabled: false)), bypass: Bool = false, sources: [KernelParameters.Source] = []) { var p = KernelParameters.build(sound: s, master: master, bypass: bypass, headphone: nil, sources: sources); sn_kernel_set_params(engine.kernel, &p); Thread.sleep(forTimeInterval: 0.3) }
    private func eq(_ gain: Double, band: Int = 5) -> SoundProfile { var s = SoundProfile(); s.eq.update(band, channel: .left) { $0.gain = gain }; return s }
    /// What macOS itself reports about the engine's taps.
    private func engineTaps() -> [CATapDescription] {
        AudioObject.system.getArray(kAudioHardwarePropertyTapList, of: AudioObjectID(0)).compactMap { id in
            var a = AudioObject.address(kAudioTapPropertyDescription), size = UInt32(MemoryLayout<Unmanaged<CATapDescription>?>.size), d: Unmanaged<CATapDescription>?
            return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &d) == noErr ? d?.takeRetainedValue() : nil
        }.filter { !$0.name.contains("listener") }
    }

    // MARK: Engine

    func test1_EqualizerProcessesSystemAudio() throws {
        XCTAssertFalse(OutputDevice.all().contains { $0.name.contains("BlackHole") }, "must work without any extra audio driver"); print("MEASURED output device: \(OutputDevice.systemDefault()?.name ?? "-")")
        let app = try play(tone(1000)); apply(); startActive(); let ears = try Listener([app, own()])
        func gain() -> Double { let l = ears.levels(1000); return l[1] - l[0] }
        XCTAssertEqual(ears.levels(1000)[0], -26.02, accuracy: 0.3, "the tone is captured at its real level")
        XCTAssertEqual(gain(), 0, accuracy: 0.05, "flat"); XCTAssertEqual(engineTaps().map(\.muteBehavior), [.mutedWhenTapped], "the original is muted, so nothing plays twice")
        apply(eq(12)); let up = gain(); XCTAssertEqual(up, 12, accuracy: 0.05); apply(eq(-18)); let down = gain(); XCTAssertEqual(down, -18, accuracy: 0.05)
        apply(eq(12), bypass: true); XCTAssertEqual(gain(), 0, accuracy: 0.05, "processing bypass"); apply(eq(12), master: .init(muted: true)); XCTAssertLessThan(ears.levels(1000)[1], -100, "mute")
        print("MEASURED system audio: +12 dB band -> \(String(format: "%+.3f", up)) dB, -18 dB band -> \(String(format: "%+.3f", down)) dB")
        engine.stopNow(); XCTAssertTrue(engineTaps().isEmpty, "no tap is left, so macOS plays natively"); XCTAssertLessThan(ears.levels(1000)[1], -100)
    }
    /// Compares SONORA's output with the player's own output on one clock: whatever breaks both was the Mac, not SONORA.
    func test2_NoGapsWhileRunning() throws {
        func cpuTime() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
        /// Places where a 440 Hz sine of 0.1 is not smooth, merged within 0.2 s.
        func breaks(_ x: [Float]) -> [Int] { var found: [Int] = []; for i in 2..<x.count where abs(x[i] - 2 * x[i - 1] + x[i - 2]) > 0.004 { if let last = found.last, i - last < 9600 { continue }; found.append(i) }; return found }
        let a = try play(tone(440, 0.1)); apply(); startActive(); let before = engine.stats(), c0 = cpuTime(), t0 = Date(); Thread.sleep(forTimeInterval: 10); let cpu = (cpuTime() - c0) / Date().timeIntervalSince(t0) * 100
        let ears = try Listener([a, own()]), r = ears.record(30), after = engine.stats(), source = breaks(r[0]), output = breaks(r[1])
        let added = output.filter { o in !source.contains { abs($0 - o) < 9600 } }
        print("MEASURED stability: 40 s run, \(r[1].count) frames compared; interruptions in the player itself \(source.count), in SONORA's output \(output.count), of those only in SONORA \(added.count); timestamp jumps \(after.discontinuities - before.discontinuities), overruns \(after.overruns - before.overruns); audio thread load \(String(format: "%.2f", after.load * 100)) %, engine CPU \(String(format: "%.2f", cpu)) %")
        XCTAssertGreaterThan(r[1].count, 1_300_000); XCTAssertTrue(added.isEmpty, "interruptions only in SONORA's output at \(added)"); XCTAssertEqual(after.overruns, before.overruns)
    }
    func test3_PerApplicationVolumeAndExclusion() throws {
        let a = try play(tone(700)), b = try play(tone(3000)); var mix = AppMixSettings(name: "a", gain: -12); let source = { KernelParameters.Source(index: 1, settings: mix, preset: nil) }
        apply(sources: [source()]); startActive(plan: TapPlan(apps: [.init(key: "a", source: 1, processes: [a])])); let ears = try Listener([a, b, own()])
        func gains() -> (Double, Double) { let x = ears.levels(700), y = ears.levels(3000); return (x[2] - x[0], y[2] - y[1]) }
        var g = gains(); XCTAssertEqual(g.0, -12, accuracy: 0.05); XCTAssertEqual(g.1, 0, accuracy: 0.05, "the other app is unaffected")
        mix.muted = true; apply(sources: [source()]); g = gains(); XCTAssertLessThan(g.0, -90); XCTAssertEqual(g.1, 0, accuracy: 0.05)
        engine.update(plan: TapPlan(excluded: [b], apps: [.init(key: "a", source: 1, processes: [a])])); Thread.sleep(forTimeInterval: 1); XCTAssertLessThan(ears.levels(3000)[2], -90, "SONORA leaves an excluded app alone"); XCTAssertEqual(engine.currentInfo().restarts, 0, "tap was updated live")
    }
    func test4_OwnPresetPerApplication() throws {
        let a = try play(tone(1000)), own = Preset(name: "p", eq: EQSettings(gains: [0, 0, 0, 0, 0, -9, 0, 0, 0, 0]))
        apply(eq(12), sources: [.init(index: 1, settings: .init(name: "a", processing: .preset), preset: own)]); startActive(plan: TapPlan(apps: [.init(key: "a", source: 1, processes: [a])])); let l = try Listener([a, self.own()]).levels(1000); XCTAssertEqual(l[1] - l[0], -9, accuracy: 0.05)
    }
    func test5_ListensBeforeTakingOver() throws {
        apply(); engine.start(.init(), plan: .init()); wait("listening") { engine.currentInfo().state == .listening }; Thread.sleep(forTimeInterval: 1); XCTAssertEqual(engine.currentInfo().state, .listening, "silence must not trigger the takeover"); XCTAssertEqual(engineTaps().map(\.muteBehavior), [.unmuted], "nothing is muted before sound arrives")
        try play(tone(1000)); wait("active") { engine.currentInfo().state == .active }
    }
    func test6_WatchdogRecoversFromStalledIO() throws {
        let a = try play(tone(1000)); apply(eq(6)); startActive(); let t = Date(); engine.simulateStall(); wait("restart") { engine.currentInfo().restarts > 0 && engine.currentInfo().state == .active }
        print("MEASURED watchdog recovery: \(String(format: "%.2f", Date().timeIntervalSince(t))) s"); Thread.sleep(forTimeInterval: 0.5); let l = try Listener([a, own()]).levels(1000); XCTAssertEqual(l[1] - l[0], 6, accuracy: 0.05)
    }
    func test7_FollowsTheDefaultOutputDevice() throws {
        let first = try XCTUnwrap(OutputDevice.systemDefault()); guard let other = OutputDevice.all().first(where: { $0.uid != first.uid }) else { throw XCTSkip("only one output device") }
        func setDefault(_ d: OutputDevice) { AudioObject.system.set(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, d.id) }
        defer { setDefault(first) }
        let a = try play(tone(1000)); apply(eq(6)); startActive(); setDefault(other); wait("switch to \(other.name)") { engine.currentInfo().device?.uid == other.uid && engine.currentInfo().state == .active }; XCTAssertEqual(engine.currentInfo().sampleRate, other.sampleRate)
        setDefault(first); wait("switch back") { engine.currentInfo().device?.uid == first.uid && engine.currentInfo().state == .active }; Thread.sleep(forTimeInterval: 0.5); let l = try Listener([a, own()]).levels(1000); XCTAssertEqual(l[1] - l[0], 6, accuracy: 0.05)
        print("MEASURED device switch: \(first.name) (\(first.sampleRate) Hz) -> \(other.name) (\(other.sampleRate) Hz) and back")
    }
    func test9_RepeatedStartStop() throws {
        let a = try play(tone(1000)); apply(eq(6)); for _ in 0..<8 { startActive(); engine.stopNow(); XCTAssertEqual(engine.currentInfo().state, .off); XCTAssertTrue(engineTaps().isEmpty) }
        XCTAssertTrue(OutputDevice.all().allSatisfy { !$0.uid.hasPrefix(AggregateDevice.uidPrefix) }, "no routing device is left behind"); startActive(); let l = try Listener([a, own()]).levels(1000); XCTAssertEqual(l[1] - l[0], 6, accuracy: 0.05)
    }
    /// Clicks, heard at the app and at SONORA's output on one clock: the distance is the delay SONORA adds.
    func testA_AddedLatency() throws {
        let clicks = try file("clicks.wav", seconds: 60) { $0 % 48000 == 24000 ? 0.5 : 0 }, a = try play(clicks)
        func shell(_ c: String) -> String { let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/bin/bash"); p.arguments = ["-c", c]; p.standardOutput = o; try? p.run(); let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return String(decoding: d, as: UTF8.self) }
        let o = AudioObject(id: OutputDevice.systemDefault()!.id)
        for s in [kAudioObjectPropertyScopeInput, kAudioObjectPropertyScopeOutput] { print("MEASURED DIAG hw scope \(s) latency \(o.get(kAudioDevicePropertyLatency, s, default: UInt32(0)) ?? 0) safety \(o.get(kAudioDevicePropertySafetyOffset, s, default: UInt32(0)) ?? 0) buffer \(o.get(kAudioDevicePropertyBufferFrameSize, default: UInt32(0)) ?? 0)") }
        for (drift, auto) in [(true, true), (false, true), (true, false), (false, false)] { for frames in [128, 512] {
            AggregateDevice.experimentDrift = drift; AggregateDevice.experimentAutoStart = auto
            apply(master: .init()); startActive(.init(outputUID: nil, bufferFrames: frames)); let ears = try Listener([a, own()]), r = ears.record(2.5), info = engine.currentInfo()
            let at = try XCTUnwrap(r[0].indices.dropLast(Int(ears.rate / 2)).max { abs(r[0][$0]) < abs(r[0][$1]) }), window = at..<min(at + Int(ears.rate / 2), r[1].count), out = try XCTUnwrap(window.max { abs(r[1][$0]) < abs(r[1][$1]) })
            let added = Double(out - at) / ears.rate * 1000
            for (_, d) in AudioObject.system.getArray(kAudioHardwarePropertyDevices, of: AudioObjectID(0)).map({ ($0, AudioObject(id: $0)) }) where (d.getString(kAudioDevicePropertyDeviceUID) ?? "").hasPrefix(AggregateDevice.uidPrefix) {
                print("MEASURED DIAG aggregate in latency \(d.get(kAudioDevicePropertyLatency, kAudioObjectPropertyScopeInput, default: UInt32(0)) ?? 0) safety \(d.get(kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeInput, default: UInt32(0)) ?? 0); out latency \(d.get(kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput, default: UInt32(0)) ?? 0) safety \(d.get(kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeOutput, default: UInt32(0)) ?? 0) buffer \(d.get(kAudioDevicePropertyBufferFrameSize, default: UInt32(0)) ?? 0); in stream latencies \(d.getArray(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, of: AudioObjectID(0)).map { AudioObject(id: $0).get(kAudioStreamPropertyLatency, default: UInt32(0)) ?? 0 })")
            }
            print("MEASURED added delay: drift \(drift) auto \(auto) \(frames)-frame buffer (\(info.bufferFrames) used): \(String(format: "%.2f", added)) ms; span \(engine.stats().spanFrames) frames, kernel \(sn_kernel_latency_frames(engine.kernel)); peak in \(abs(r[0][at])) out \(abs(r[1][out])); shown \(String(format: "%.2f", info.latencyMs))"); engine.stopNow()
        } }
        AggregateDevice.experimentDrift = true; AggregateDevice.experimentAutoStart = true
        // Idle diagnosis
        func state(_ what: String) { print("MEASURED DIAG idle \(what): running somewhere \(o.get(kAudioDevicePropertyDeviceIsRunningSomewhere, default: UInt32(0)) ?? 9), by us \(o.get(kAudioDevicePropertyDeviceIsRunning, default: UInt32(0)) ?? 9); playing \(AudioProcess.all().filter(\.isPlaying).map { "\($0.pid) \($0.bundleID)" }); \(shell("pmset -g assertions | grep -iE 'audio|sound' | tr -s ' ' | tr '\\n' ';'"))") }
        players.forEach { $0.terminate() }; Thread.sleep(forTimeInterval: 3); state("nothing at all"); let t = try play(tone(1000)); XCTAssertGreaterThan(t, 0); state("player only")
        engine.idleAfter = 2; startActive(); state("engine + player"); players.last?.terminate(); wait("pause") { engine.currentInfo().idle }; for i in 0..<8 { state("paused \(i) s"); Thread.sleep(forTimeInterval: 1) }; engine.stopNow(); for i in 0..<4 { state("stopped \(i) s"); Thread.sleep(forTimeInterval: 1) }
    }
    func testB_AudioUnitHosting() throws {
        let a = try play(tone(1000)); apply(); startActive(); let ears = try Listener([a, own()]); func gain() -> Double { let l = ears.levels(1000); return l[1] - l[0] }
        let d = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_LowPassFilter, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0), ready = expectation(description: "load"); var unit: AVAudioUnit?
        AVAudioUnit.instantiate(with: d) { u, _ in unit = u; ready.fulfill() }; wait(for: [ready], timeout: 10); let au = try XCTUnwrap(unit).audioUnit; var status: OSStatus = 0
        var node: OpaquePointer? = try XCTUnwrap(sn_plugin_node_create(au, engine.currentInfo().sampleRate, 4096, &status)); AudioUnitSetParameter(au, kLowPassParam_CutoffFrequency, kAudioUnitScope_Global, 0, 100, 0)
        let chain = withUnsafePointer(to: &node) { sn_plugin_chain_create($0, 1) }, installed = expectation(description: "installed"); engine.setInsert(sn_plugin_chain_render, UnsafeMutableRawPointer(chain)) { installed.fulfill() }; wait(for: [installed], timeout: 3); Thread.sleep(forTimeInterval: 0.4)
        XCTAssertLessThan(gain(), -20, "the plugin's low-pass must be audible"); XCTAssertEqual(sn_plugin_node_take_error(node), noErr); sn_plugin_node_set_bypass(node, true); Thread.sleep(forTimeInterval: 0.2); XCTAssertEqual(gain(), 0, accuracy: 0.05, "plugin bypass")
        let gone = expectation(description: "removed"); engine.setInsert(nil, nil) { gone.fulfill() }; wait(for: [gone], timeout: 3); Thread.sleep(forTimeInterval: 0.4); sn_plugin_chain_destroy(chain); sn_plugin_node_destroy(node); XCTAssertEqual(gain(), 0, accuracy: 0.05)
    }

    /// Without sound the engine lets go of the device, so the Mac can sleep, and continues with the next sound.
    func testE_PausesWhenNothingPlaysAndResumes() throws {
        func hardwareRuns() -> Bool { AudioObject(id: OutputDevice.systemDefault()!.id).get(kAudioDevicePropertyDeviceIsRunningSomewhere, default: UInt32(0)) != 0 }
        engine.idleAfter = 2; let first = try play(tone(1000)); XCTAssertGreaterThan(first, 0); apply(eq(6)); startActive(); Thread.sleep(forTimeInterval: 3); XCTAssertFalse(engine.currentInfo().idle, "keeps running while something plays")
        players.last?.terminate(); let quiet = Date(); wait("pause") { engine.currentInfo().idle }; let pausedAfter = Date().timeIntervalSince(quiet); wait("hardware released", 5) { !hardwareRuns() }
        let url = try tone(1000), p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); p.arguments = [url.path]; try p.run(); players.append(p)
        var began: Date?; wait("resume") { if began == nil, let o = AudioProcess.object(for: p.processIdentifier), AudioObject(id: o).get(kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) != 0 { began = Date() }; return began != nil && !engine.currentInfo().idle }
        let delay = Date().timeIntervalSince(try XCTUnwrap(began)); Thread.sleep(forTimeInterval: 0.5); XCTAssertEqual(engine.currentInfo().restarts, 0); let l = try Listener([XCTUnwrap(AudioProcess.object(for: p.processIdentifier)), own()]).levels(1000); XCTAssertEqual(l[1] - l[0], 6, accuracy: 0.05)
        print("MEASURED pause without sound: after \(String(format: "%.1f", pausedAfter)) s (limit set to 2 s), output device released, resumed within \(String(format: "%.0f", delay * 1000)) ms of the next sound")
    }

    /// Last, because the virtual sound device of a CI machine can stop working after its rate was changed.
    func testZ_SampleRateChange() throws {
        let original = try XCTUnwrap(OutputDevice.systemDefault()); var notes: [String] = []
        defer { AudioObject.system.set(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, original.id) }
        for d in OutputDevice.all() {
            let o = AudioObject(id: d.id), rates = o.getArray(kAudioDevicePropertyAvailableNominalSampleRates, of: AudioValueRange()).map(\.mMinimum)
            guard let other = rates.first(where: { $0 != d.sampleRate }) else { notes.append("\(d.name): one rate only \(rates)"); continue }
            func setRate(_ r: Double) { o.set(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, Float64(r)); wait("\(r) Hz") { o.get(kAudioDevicePropertyNominalSampleRate, default: Float64(0)) == r }; Thread.sleep(forTimeInterval: 0.5) }
            AudioObject.system.set(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, d.id); Thread.sleep(forTimeInterval: 0.5)
            // Control without SONORA: does this device still play after its rate changed?
            setRate(other); let alone = try play(tone(1000)), control = try Listener([alone]).levels(1000)[0]; players.last?.terminate(); setRate(d.sampleRate)
            guard control > -27, control < -25 else { notes.append("\(d.name): no sound at \(other) Hz even without SONORA (\(control) dB)"); continue }
            let a = try play(tone(1000)); apply(eq(6)); startActive(); setRate(other); wait("engine at \(other) Hz") { engine.currentInfo().sampleRate == other && engine.currentInfo().state == .active }; Thread.sleep(forTimeInterval: 1)
            let l = try Listener([a, own()]).levels(1000); print("MEASURED sample rate change on \(d.name): \(d.sampleRate) -> \(other) Hz, +6 dB band -> \(String(format: "%+.3f", l[1] - l[0])) dB"); XCTAssertEqual(l[1] - l[0], 6, accuracy: 0.05); engine.stopNow(); setRate(d.sampleRate); return
        }
        print("MEASURED sample rate change: not testable here: \(notes.joined(separator: "; "))"); throw XCTSkip(notes.joined(separator: "; "))
    }

    // MARK: The packaged app (SONORA_APP points at the .app taken from the DMG)

    private func launchPackagedApp(_ change: (inout Configuration) -> Void) throws -> Process {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["SONORA_APP"], "SONORA_APP is not set"), folder = FileManager.default.temporaryDirectory.appendingPathComponent("packaged-\(UUID().uuidString)")
        var c = Configuration(); c.sound = eq(12); c.master.limiter.enabled = false; change(&c); ConfigurationStore(folder: folder).saveNow(c)
        let p = Process(), env = ProcessInfo.processInfo.environment; p.executableURL = URL(fileURLWithPath: path + "/Contents/MacOS/SONORA"); p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.environment = ["HOME": env["HOME"] ?? "", "USER": env["USER"] ?? "", "TMPDIR": env["TMPDIR"] ?? "", "PATH": "/usr/bin:/bin", "SONORA_DATA_DIR": folder.path]; try p.run(); players.append(p); return p
    }
    /// Waits until the app's own output carries the tone at the expected gain.
    private func expectGain(_ target: Double, source: AudioObjectID, app: Process, _ what: String) throws {
        wait("\(what): audio object") { AudioProcess.object(for: app.processIdentifier) != nil }
        let ears = try Listener([source, XCTUnwrap(AudioProcess.object(for: app.processIdentifier))]), end = Date().addingTimeInterval(12); var g = 0.0
        repeat { let l = ears.levels(1000, 0.5); g = l[1] - l[0] } while abs(g - target) > 0.05 && Date() < end
        XCTAssertEqual(g, target, accuracy: 0.05, what); print("MEASURED packaged app, \(what): \(String(format: "%+.3f", g)) dB")
    }
    private func ps(_ field: String, _ pid: Int32) throws -> String { let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-o", field + "=", "-p", "\(pid)"]; p.standardOutput = o; try p.run(); let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    private func cpuPercent(_ pid: Int32) throws -> Double { func t() throws -> Double { try ps("cputime", pid).split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) } }; let a = try t(); Thread.sleep(forTimeInterval: 8); return (try t() - a) / 8 * 100 }

    func testC_PackagedAppFromTheDMG() throws {
        let a = try play(tone(1000, seconds: 120)), app = try launchPackagedApp { $0.settings.startMinimized = true }; try expectGain(12, source: a, app: app, "saved EQ of +12 dB at 1 kHz")
        let cpu = try cpuPercent(app.processIdentifier), memory = (Double(try ps("rss", app.processIdentifier)) ?? 0) / 1024, t = Date()
        XCTAssertTrue(try XCTUnwrap(NSRunningApplication(processIdentifier: app.processIdentifier)).terminate()); while app.isRunning, Date().timeIntervalSince(t) < 6 { Thread.sleep(forTimeInterval: 0.05) }; XCTAssertFalse(app.isRunning, "quits promptly")
        print("MEASURED packaged app in the background: \(String(format: "%.1f", cpu)) % CPU, \(String(format: "%.0f", memory)) MB, quits in \(String(format: "%.2f", Date().timeIntervalSince(t))) s")
    }
    func testD_PackagedAppRestartsAfterACrash() throws {
        let a = try play(tone(1000, seconds: 120)); var app = try launchPackagedApp { _ in }; try expectGain(12, source: a, app: app, "with its window open"); let sampler = Process(); sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample"); sampler.arguments = ["\(app.processIdentifier)", "4", "-file", "/tmp/window-sample.txt"]; try sampler.run(); print("MEASURED packaged app with its window open: \(String(format: "%.1f", try cpuPercent(app.processIdentifier))) % CPU")
        kill(app.processIdentifier, SIGKILL); wait("process gone", 5) { !app.isRunning }; app = try launchPackagedApp { $0.settings.startMinimized = true }; try expectGain(12, source: a, app: app, "after being killed and relaunched")
    }
}
