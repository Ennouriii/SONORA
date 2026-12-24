import AVFoundation
import Accelerate
import AppKit
import CoreAudio
import XCTest
@testable import SawTone

/// Listens to several processes at once through macOS audio taps, on one clock. Nothing has to be installed.
private final class Listener {
    private final class Store { var data: [[Float]]; var on = false, block = 0; let lock = NSLock(); init(_ n: Int) { data = Array(repeating: [], count: n) } }
    private let taps: [ProcessTap], device: AggregateDevice, store: Store
    private var proc: AudioDeviceIOProcID?
    let rate: Double
    var blocks: Int { store.block }

    convenience init(_ processes: [AudioObjectID]) throws { try self.init(groups: processes.map { [$0] }) }
    /// One track per group. `bound` taps the device's own stream instead of a mix that macOS makes.
    init(groups processes: [[AudioObjectID]], bound: Bool = false, everything: Bool = false) throws {
        let uid = bound ? OutputDevice.systemDefault()?.uid : nil
        taps = try processes.map { try ProcessTap(.only($0), mute: .unmuted, name: "SawTone test listener", deviceUID: uid) } + (everything ? [ProcessTap(.everythingExcept([]), mute: .unmuted, name: "SawTone test listener", deviceUID: uid)] : [])
        device = try AggregateDevice(output: try XCTUnwrap(OutputDevice.systemDefault()), taps: taps)
        rate = device.sampleRate; store = Store(taps.count)
        let first = device.hardwareInputStreams, store = store
        XCTAssertEqual(AudioDeviceCreateIOProcIDWithBlock(&proc, device.id, nil) { _, input, _, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            store.lock.lock(); defer { store.lock.unlock() }
            guard store.on else { return }
            store.block = first < buffers.count ? Int(buffers[first].mDataByteSize) / 4 / max(1, Int(buffers[first].mNumberChannels)) : 0
            for t in store.data.indices where first + t < buffers.count {
                let b = buffers[first + t], channels = max(1, Int(b.mNumberChannels)), n = Int(b.mDataByteSize) / 4 / channels
                guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { store.data[t].append(contentsOf: repeatElement(0, count: n)); continue }
                for i in 0..<n { store.data[t].append(p[i * channels]) }
            }
        }, noErr)
        device.disableHardwareInputs(for: proc!)
        XCTAssertEqual(AudioDeviceStart(device.id, proc), noErr); Thread.sleep(forTimeInterval: 0.3)
    }
    /// Explicit, because a failed assertion unwinds without releasing Swift objects.
    func stop() { guard let p = proc else { return }; proc = nil; AudioDeviceStop(device.id, p); AudioDeviceDestroyIOProcID(device.id, p) }
    deinit { stop() }

    func record(_ seconds: Double) -> [[Float]] {
        store.lock.lock(); store.data = store.data.map { _ in [] }; store.on = true; store.lock.unlock()
        Thread.sleep(forTimeInterval: seconds)
        store.lock.lock(); defer { store.lock.unlock() }; store.on = false; return store.data
    }
    static func record(_ all: [Listener], _ seconds: Double) -> [[[Float]]] {
        for l in all { l.store.lock.lock(); l.store.data = l.store.data.map { _ in [] }; l.store.on = true; l.store.lock.unlock() }
        Thread.sleep(forTimeInterval: seconds)
        return all.map { l in l.store.lock.lock(); defer { l.store.lock.unlock() }; l.store.on = false; return l.store.data }
    }
    /// Level of one frequency per process, in dBFS.
    func levels(_ f: Double, _ seconds: Double = 0.8) -> [Double] { record(seconds).map { level($0, f, rate: rate, reference: 1, from: 0) } }
}

/// End-to-end tests on the Mac's normal output device: `afplay` plays, SawTone captures, processes and plays back.
/// They need the system-audio permission, so they run only with SAWTONE_E2E=1 (see scripts/ci-audio.sh).
final class SystemAudioTests: XCTestCase {
    private var engine: SystemAudioEngine!
    private var players: [Process] = []
    private var listeners: [Listener] = []
    private func listen(_ processes: [AudioObjectID]) throws -> Listener { let l = try Listener(processes); listeners.append(l); return l }
    private let rate = 48000.0

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SAWTONE_E2E"] == "1", "needs the system-audio permission")
        continueAfterFailure = false; engine = SystemAudioEngine()
    }
    override func tearDown() { engine?.stopNow(); engine = nil; listeners.forEach { $0.stop() }; listeners = []; players.forEach { $0.terminate() }; players = [] }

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
    private func wait(_ what: String, _ timeout: Double = 10, _ condition: () -> Bool) { let end = Date().addingTimeInterval(timeout); while !condition(), Date() < end { Thread.sleep(forTimeInterval: 0.02) }; XCTAssertTrue(condition(), "timed out: \(what); missing: \(condition() ? [] : engine.missingSound().map(\.text)); state \(engine.currentInfo())") }
    private func startActive(_ options: SystemAudioEngine.Options = .init(), plan: TapPlan = .init()) { engine.start(options, plan: plan); wait("engine active") { engine.currentInfo().state == .active }; Thread.sleep(forTimeInterval: 0.4) }
    private func apply(_ s: SoundProfile = .init(), master: MasterSettings = .init(limiter: .init(enabled: false)), bypass: Bool = false, sources: [KernelParameters.Source] = []) { var p = KernelParameters.build(sound: s, master: master, bypass: bypass, headphone: nil, sources: sources); st_kernel_set_params(engine.kernel, &p); Thread.sleep(forTimeInterval: 0.3) }
    /// The virtual Mac now and then stalls for a moment, which spoils a single reading. A real error persists.
    private func expect(_ target: Double, _ what: String, accuracy: Double = 0.05, _ gain: () -> Double) { var g = gain(); for _ in 0..<3 where !(abs(g - target) <= accuracy) { g = gain() }; XCTAssertEqual(g, target, accuracy: accuracy, abs(g - target) <= accuracy ? what : "\(what); \(engine.stats()); missing: \(engine.missingSound().map(\.text))") }
    /// Repeats a reading for up to 12 s. A listener that does not even hear the player proves nothing about SawTone and is
    /// replaced. If no listener ever hears the player, the result is not a number.
    private func lastingGain(_ target: Double, _ ids: [AudioObjectID]) throws -> Double {
        let end = Date().addingTimeInterval(12); var g = Double.nan, ears = try listen(ids)
        repeat {
            let l = ears.levels(1000, 0.5); g = l[0] > -60 ? l[1] - l[0] : .nan
            if g.isNaN { print("MEASURED a listener that heard nothing was replaced"); ears.stop(); ears = try listen(ids) }
        } while !(abs(g - target) <= 0.05) && Date() < end
        return g
    }
    private func eq(_ gain: Double, band: Int = 5) -> SoundProfile { var s = SoundProfile(); s.eq.update(band, channel: .left) { $0.gain = gain }; return s }
    /// What macOS itself reports about the engine's taps.
    private func engineTaps() -> [CATapDescription] {
        AudioObject.system.getArray(kAudioHardwarePropertyTapList, of: AudioObjectID(0)).compactMap { id in
            var a = AudioObject.address(kAudioTapPropertyDescription), size = UInt32(MemoryLayout<Unmanaged<CATapDescription>?>.size), d: Unmanaged<CATapDescription>?
            return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &d) == noErr ? d?.takeRetainedValue() : nil
        }.filter { !$0.name.contains("listener") && !$0.name.contains("guard") }
    }

    // MARK: Engine

    func test1_EqualizerProcessesSystemAudio() throws {
        XCTAssertFalse(OutputDevice.all().contains { $0.name.contains("BlackHole") }, "must work without any extra audio driver"); print("MEASURED output device: \(OutputDevice.systemDefault()?.name ?? "-")")
        let app = try play(tone(1000)); apply(); startActive(); let ears = try listen([app, own()])
        func gain() -> Double { let l = ears.levels(1000); return l[1] - l[0] }
        XCTAssertEqual(ears.levels(1000)[0], -26.02, accuracy: 0.3, "the tone is captured at its real level")
        expect(0, "flat", gain); XCTAssertEqual(engineTaps().map(\.muteBehavior), [.mutedWhenTapped], "the original is muted, so nothing plays twice")
        apply(eq(12)); expect(12, "+12 dB", gain); let up = gain(); apply(eq(-18)); expect(-18, "-18 dB", gain); let down = gain()
        apply(eq(12), bypass: true); expect(0, "processing bypass", gain); apply(eq(12), master: .init(muted: true)); XCTAssertLessThan(ears.levels(1000)[1], -100, "mute")
        print("MEASURED system audio: +12 dB band -> \(String(format: "%+.3f", up)) dB, -18 dB band -> \(String(format: "%+.3f", down)) dB")
        engine.stopNow(); XCTAssertTrue(engineTaps().isEmpty, "no tap is left, so macOS plays natively"); XCTAssertLessThan(ears.levels(1000)[1], -100)
    }
    /// Compares SawTone's output with the player's own output on one clock: whatever breaks both was the Mac, not SawTone.
    func test2_NoGapsWhileRunning() throws {
        func cpuTime() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
        /// Places where a 440 Hz sine of 0.1 is not smooth, merged within 0.2 s.
        func breaks(_ x: [Float]) -> [Int] { var found: [Int] = []; for i in 2..<x.count where abs(x[i] - 2 * x[i - 1] + x[i - 2]) > 0.004 { if let last = found.last, i - last < 9600 { continue }; found.append(i) }; return found }
        let a = try play(tone(440, 0.1, seconds: 170)); apply(); startActive(); executionTimeAllowance = 300
        // A virtual Mac can miss a deadline. Then the measurement is repeated; a fault of SawTone would show up again. If the
        // test player itself keeps stuttering, the machine is too busy to prove anything about SawTone.
        for attempt in 1...3 {
            let before = engine.stats(), c0 = cpuTime(), t0 = Date(); Thread.sleep(forTimeInterval: 10); let cpu = (cpuTime() - c0) / Date().timeIntervalSince(t0) * 100
            let ears = try listen([a, own()]), r = ears.record(30), after = engine.stats(), source = breaks(r[0]), output = breaks(r[1])
            let added = output.filter { o in !source.contains { abs($0 - o) < 9600 } }
            print("MEASURED stability: 40 s run, \(r[1].count) frames compared; interruptions in the player itself \(source.count), in SawTone's output \(output.count), of those only in SawTone \(added.count); timestamp jumps \(after.discontinuities - before.discontinuities), overruns \(after.overruns - before.overruns); audio thread load \(String(format: "%.2f", after.load * 100)) %, engine CPU \(String(format: "%.2f", cpu)) %")
            ears.stop(); if attempt < 3, source.count > 3 || (!added.isEmpty && (attempt == 1 || after.discontinuities != before.discontinuities)) { continue }
            if source.count > 3 { throw XCTSkip("the test player was interrupted \(source.count) times by the machine itself") }
            XCTAssertGreaterThan(r[1].count, 1_300_000)
            // A jump of the clock means that the whole machine stood still. What SawTone makes of that is up to testJ.
            if !added.isEmpty, after.discontinuities != before.discontinuities { throw XCTSkip("the machine itself stood still in all three attempts") }
            XCTAssertTrue(added.isEmpty, "interruptions only in SawTone's output at \(added)"); XCTAssertEqual(after.overruns, before.overruns); break
        }
    }
    func test3_PerApplicationVolumeAndExclusion() throws {
        let a = try play(tone(700)), b = try play(tone(3000)); var mix = AppMixSettings(name: "a", gain: -12); let source = { KernelParameters.Source(index: 1, settings: mix, preset: nil) }
        apply(sources: [source()]); startActive(plan: TapPlan(apps: [.init(key: "a", source: 1, processes: [a])])); let ears = try listen([a, b, own()])
        func first() -> Double { let x = ears.levels(700); return x[2] - x[0] }; func second() -> Double { let y = ears.levels(3000); return y[2] - y[1] }
        expect(-12, "app gain", first); expect(0, "the other app is unaffected", second)
        mix.muted = true; apply(sources: [source()]); XCTAssertLessThan(first(), -90); expect(0, "the other app still plays", second)
        engine.update(plan: TapPlan(excluded: [b], apps: [.init(key: "a", source: 1, processes: [a])])); Thread.sleep(forTimeInterval: 1); XCTAssertLessThan(ears.levels(3000)[2], -90, "SawTone leaves an excluded app alone"); XCTAssertEqual(engine.currentInfo().restarts, 0, "tap was updated live")
    }
    func test4_OwnPresetPerApplication() throws {
        let a = try play(tone(1000)), own = Preset(name: "p", eq: EQSettings(gains: [0, 0, 0, 0, 0, -9, 0, 0, 0, 0]))
        apply(eq(12), sources: [.init(index: 1, settings: .init(name: "a", processing: .preset), preset: own)]); startActive(plan: TapPlan(apps: [.init(key: "a", source: 1, processes: [a])])); let ears = try listen([a, self.own()]); expect(-9, "gain") { let l = ears.levels(1000); return l[1] - l[0] }
    }
    func test5_ListensBeforeTakingOver() throws {
        apply(); engine.start(.init(), plan: .init()); wait("listening") { engine.currentInfo().state == .listening }; Thread.sleep(forTimeInterval: 1); XCTAssertEqual(engine.currentInfo().state, .listening, "silence must not trigger the takeover"); XCTAssertEqual(engineTaps().map(\.muteBehavior), [.unmuted], "nothing is muted before sound arrives")
        try play(tone(1000)); let pid = players.last!.processIdentifier, end = Date().addingTimeInterval(10)
        while !AudioProcess.all().contains(where: { $0.pid == pid && $0.isPlaying }), Date() < end { Thread.sleep(forTimeInterval: 0.1) }
        guard Date() < end else { throw XCTSkip("macOS did not start the sound of the test player") }
        wait("active") { engine.currentInfo().state == .active }
    }
    func test6_WatchdogRecoversFromStalledIO() throws {
        let a = try play(tone(1000)); apply(eq(6)); startActive(); let t = Date(); engine.simulateStall(); wait("restart") { engine.currentInfo().restarts > 0 && engine.currentInfo().state == .active }
        print("MEASURED watchdog recovery: \(String(format: "%.2f", Date().timeIntervalSince(t))) s"); Thread.sleep(forTimeInterval: 0.5); XCTAssertEqual(try lastingGain(6, [a, own()]), 6, accuracy: 0.05, "gain; missing: \(engine.missingSound().map(\.text))")
    }
    func test7_FollowsTheDefaultOutputDevice() throws {
        let first = try XCTUnwrap(OutputDevice.systemDefault()); guard let other = OutputDevice.all().first(where: { $0.uid != first.uid }) else { throw XCTSkip("only one output device") }
        func setDefault(_ d: OutputDevice) { AudioObject.system.set(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, d.id) }
        defer { setDefault(first) }
        let a = try play(tone(1000)); apply(eq(6)); startActive(); setDefault(other); wait("switch to \(other.name)") { engine.currentInfo().device?.uid == other.uid && engine.currentInfo().state == .active }; XCTAssertEqual(engine.currentInfo().sampleRate, other.sampleRate)
        setDefault(first); wait("switch back") { engine.currentInfo().device?.uid == first.uid && engine.currentInfo().state == .active }; Thread.sleep(forTimeInterval: 0.5); let ears = try listen([a, own()]); expect(6, "gain") { let l = ears.levels(1000); return l[1] - l[0] }
        print("MEASURED device switch: \(first.name) (\(first.sampleRate) Hz) -> \(other.name) (\(other.sampleRate) Hz) and back")
    }
    func test9_RepeatedStartStop() throws {
        let a = try play(tone(1000)); apply(eq(6)); for _ in 0..<8 { startActive(); engine.stopNow(); XCTAssertEqual(engine.currentInfo().state, .off); wait("macOS has removed the taps", 2) { engineTaps().isEmpty } }
        XCTAssertTrue(OutputDevice.all().allSatisfy { !$0.uid.hasPrefix(AggregateDevice.uidPrefix) }, "no routing device is left behind"); startActive(); let ears = try listen([a, own()]); expect(6, "gain") { let l = ears.levels(1000); return l[1] - l[0] }
    }
    /// Clicks, heard at the app and at SawTone's output on one clock: the distance is the delay SawTone adds.
    func testA_AddedLatency() throws {
        let clicks = try file("clicks.wav", seconds: 60) { $0 % 48000 == 24000 ? 0.5 : 0 }, a = try play(clicks)
        for frames in [128, 512] {
            apply(master: .init()); startActive(.init(outputUID: nil, bufferFrames: frames)); let ears = try listen([a, own()]), r = ears.record(2.5), info = engine.currentInfo()
            let at = try XCTUnwrap(r[0].indices.dropLast(Int(ears.rate / 2)).max { abs(r[0][$0]) < abs(r[0][$1]) }), window = at..<min(at + Int(ears.rate / 2), r[1].count), out = try XCTUnwrap(window.max { abs(r[1][$0]) < abs(r[1][$1]) })
            XCTAssertGreaterThan(abs(r[0][at]), 0.2, "click found"); XCTAssertGreaterThan(abs(r[1][out]), 0.2, "click came through")
            // The listener works in blocks of 512 frames and SawTone in blocks of `frames`; it cannot tell time more finely.
            let heard = Double(out - at) / ears.rate * 1000, scheduled = (Double(engine.stats().spanFrames) + Double(st_kernel_latency_frames(engine.kernel))) / info.sampleRate * 1000
            print("MEASURED added delay: \(frames)-frame buffer (\(info.bufferFrames) used): macOS schedules \(String(format: "%.1f", scheduled)) ms, a click was heard \(String(format: "%.1f", heard)) ms later, the app shows \(String(format: "%.1f", info.addedMs)) ms")
            XCTAssertEqual(info.bufferFrames, frames); XCTAssertEqual(info.addedMs, scheduled, accuracy: 2, "the displayed latency is the real one"); XCTAssertEqual(heard, scheduled, accuracy: 1000 * Double(frames + 512) / info.sampleRate + 3); engine.stopNow()
        }
    }
    /// The two short routes: same result as the standard one, original muted, recovery, nothing left behind.
    func testF_ShortRoutes() throws {
        let a = try play(tone(1000, seconds: 120))
        for route in [CaptureRoute.stream, .split] {
            apply(eq(12)); startActive(.init(bufferFrames: 256, route: route)); let info = engine.currentInfo()
            print("MEASURED route \(route.rawValue): in use \(info.route.rawValue), \(info.bufferFrames) frames, adds \(String(format: "%.1f", info.addedMs)) ms\(info.routeProblem.map { "; not possible: " + $0 } ?? "")")
            XCTAssertEqual(info.route, route); let both = [a, try own()]
            XCTAssertEqual(try lastingGain(12, both), 12, accuracy: 0.05, "+12 dB through \(route)"); XCTAssertEqual(engineTaps().map(\.muteBehavior), [.mutedWhenTapped])
            engine.simulateStall(); wait("recovery") { engine.currentInfo().builds > info.builds && engine.currentInfo().state == .active }; Thread.sleep(forTimeInterval: 0.5); XCTAssertEqual(try lastingGain(12, both), 12, accuracy: 0.05, "after recovery")
            engine.update(plan: TapPlan(apps: [.init(key: "test", source: 1, processes: [a])])); Thread.sleep(forTimeInterval: 0.6); apply(eq(12), sources: [.init(index: 1, settings: { var s = AppMixSettings(name: "test"); s.gain = -6; return s }(), preset: nil)]); XCTAssertEqual(try lastingGain(6, both), 6, accuracy: 0.05, "own volume through \(route)")
            engine.stopNow(); XCTAssertTrue(engineTaps().isEmpty)
        }
    }
    /// On macOS 26 a short route can lose an app for good after that app stuttered. The guard has to get it back, and it
    /// must not react to sound that merely starts and stops. See SoundGuard.swift.
    func testI_AppThatStuttersIsNotLost() throws {
        func cpuTime() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
        executionTimeAllowance = 400
        let one = try tone(1000, 0.05, seconds: 60), two = try tone(3000, 0.05, seconds: 60), pulses = try file("pulses.wav", seconds: 60) { i in (i / 4800) % 7 < 2 ? 0.1 * Float(sin(2 * .pi * 500 * Double(i) / 48000)) : 0 }
        for (route, frames) in [(CaptureRoute.stream, 128), (.split, 128), (.mix, 128), (.mix, 512)] {
            players.forEach { $0.terminate() }; players = []; try play(pulses); apply()
            // The engine counts on from one round to the next.
            let start = engine.currentInfo(), known = engine.missingSound().count; startActive(.init(bufferFrames: frames, route: route)); let c0 = cpuTime(); Thread.sleep(forTimeInterval: 8); let cpu = (cpuTime() - c0) / 8 * 100, listens = engine.currentInfo().checks - start.checks, pulsing = engine.currentInfo().losses - start.losses
            let short = try tone(800, 0.05, seconds: 1.3); for _ in 0..<4 { try play(short); Thread.sleep(forTimeInterval: 1) }; let starting = engine.currentInfo().losses - start.losses - pulsing
            players.forEach { $0.terminate() }; players = []; try play(one); try play(two); let pid = players[0].processIdentifier; st_kernel_set_analyzer_enabled(engine.kernel, true)
            /// Both tones over the last 0.25 s.
            func heard() -> Bool { var l = [Float](repeating: 0, count: 12000), r = l; return st_kernel_copy_analyzer(engine.kernel, true, &l, &r, 12000) && [1000.0, 3000].allSatisfy { abs(level(l, $0, rate: 48000, reference: 0.05, from: 0)) < 1 } }
            Thread.sleep(forTimeInterval: 1); let before = engine.currentInfo(); var times: [String] = []
            for ms in [50, 200, 400, 200] {
                kill(pid, SIGSTOP); usleep(UInt32(ms) * 1000); kill(pid, SIGCONT); let began = Date(); Thread.sleep(forTimeInterval: 0.3)
                wait("\(route) \(frames): both apps are heard after \(ms) ms", 20) { heard() }; times.append(String(format: "%.1f", Date().timeIntervalSince(began))); Thread.sleep(forTimeInterval: 1.2)
            }
            let after = engine.currentInfo(); st_kernel_set_analyzer_enabled(engine.kernel, false); engine.stopNow()
            print("MEASURED stutter on \(route.rawValue) \(frames): both apps back after \(times.joined(separator: ", ")) s (50, 200, 400, 200 ms stutter); fetched back \(after.losses - before.losses) times, ends on \(after.route.rawValue) \(after.bufferFrames); false alarms: \(pulsing) with pulsing sound, \(starting) while apps start and stop; pulsing sound: \(listens) checks in 8 s, engine CPU \(String(format: "%.1f", cpu)) %")
            // With a single app, a real loss is a total one. A virtual Mac also causes those by itself now and then.
            let found = engine.missingSound().dropFirst(known); for m in found { print("MEASURED missing sound | \(m.text)") }
            XCTAssertEqual(found.prefix(pulsing).filter { $0.got > 0 }.count, 0, "false alarms with pulsing sound"); XCTAssertEqual(starting, 0, "false alarms while apps start and stop")
        }
    }
    /// Every real-time slot of the machine is taken for a moment, as on a badly overloaded Mac.
    private func stall(_ ms: Double) {
        var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb); let unit = 1e6 * Double(tb.denom) / Double(tb.numer)
        for _ in 0..<(ProcessInfo.processInfo.processorCount * 2) {
            let t = Thread {
                var p = thread_time_constraint_policy_data_t(period: UInt32(ms * unit), computation: UInt32(min(ms, 50) * unit), constraint: UInt32(ms * unit), preemptible: 0)
                _ = withUnsafeMutablePointer(to: &p) { $0.withMemoryRebound(to: integer_t.self, capacity: 4) { thread_policy_set(mach_thread_self(), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, 4) } }
                let end = mach_absolute_time() + UInt64(ms * unit); while mach_absolute_time() < end {}
            }
            t.qualityOfService = .userInteractive; t.start()
        }
    }
    /// After such a moment macOS 26 can deliver every buffer with a piece missing, without end. SawTone has to notice and
    /// reconnect. What counts is the sound inside SawTone: a tap that listens from outside can be damaged as well.
    func testJ_SoundIsWholeAgainAfterAStall() throws {
        executionTimeAllowance = 200; try play(tone(440, 0.1, seconds: 180)); apply(); let kernel = engine.kernel; startActive(); st_kernel_set_analyzer_enabled(kernel, true); Thread.sleep(forTimeInterval: 1.5)
        for ms in [100.0, 200, 300, 300, 300, 300] {
            stall(ms); let known = engine.missingSound().count; var picture = "", longest = 0, now = 0
            for _ in 0..<32 {
                Thread.sleep(forTimeInterval: 0.2); var l = [Float](repeating: 0, count: 9600), r = l; guard st_kernel_copy_analyzer(kernel, false, &l, &r, 9600) else { picture += "?"; continue }
                var bad = 0, peak: Float = 0
                for i in 2..<9600 { let bend: Float = l[i] - 2 * l[i - 1] + l[i - 2]; if abs(bend) > 0.004 { bad += 1 }; peak = max(peak, abs(l[i])) }
                let silent = peak < 0.05
                let broken = silent || bad > 9; now = broken ? now + 1 : 0; longest = max(longest, now)
                if silent { picture += "_" } else if bad > 9 { picture += "X" } else { picture += bad > 0 ? "x" : "." }
            }
            let took = String(format: "%.1f", Double(longest) * 0.2), found = engine.missingSound().dropFirst(known).map(\.text)
            print("MEASURED \(Int(ms)) ms stall of the Mac: \(picture) (0.2 s each; X damaged, _ silent), \(took) s until the sound was whole; \(found)")
            XCTAssertLessThan(longest, 15, "still damaged or silent after 3 s")
        }
        st_kernel_set_analyzer_enabled(kernel, false)
    }
    // PROBE-BEGIN
    func testP_AfterAStall() throws {
        executionTimeAllowance = 590
        func spots(_ x: ArraySlice<Float>) -> [Int] { var f: [Int] = []; for i in (x.startIndex + 2)..<x.endIndex where abs(x[i] - 2 * x[i - 1] + x[i - 2]) > 0.004 { if let l = f.last, i - l < 8 { continue }; f.append(i) }; return f }
        func sign(_ x: ArraySlice<Float>) -> Character { let peak = x.reduce(0) { max($0, abs($1)) }; if peak < 0.001 { return "_" }; let n = spots(x).count; return n == 0 ? (peak < 0.08 ? "-" : ".") : (n > 9 ? "X" : Character("\(n)")) }
        func picture(_ x: [Float]) -> String { String(stride(from: 0, to: x.count - 6000, by: 12000).map { sign(x[$0..<min(x.count, $0 + 12000)]) }) }
        let a = try play(tone(440, 0.1, seconds: 580)); apply(); let kernel = engine.kernel; st_kernel_set_analyzer_enabled(kernel, true)
        for (route, frames) in [(CaptureRoute.mix, 512), (.stream, 128), (.split, 128)] {
            startActive(.init(bufferFrames: frames, route: route))
            for ms in route == .mix ? [0.0, 20, 60, 150, 300, 60, 150, 300, 300, 300] : [0.0, 20, 60, 150, 300] {
                let both = try listen([a, own()]), alone = try listen([own()]), before = engine.stats(), known = engine.missingSound().count, info = engine.currentInfo()
                var shape: [Float]?; var pre: [Character] = [], post: [Character] = []; let done = DispatchSemaphore(value: 0)
                Thread.detachNewThread {
                    for _ in 0..<28 { Thread.sleep(forTimeInterval: 0.25); for side in [false, true] { var l = [Float](repeating: 0, count: 8000), r = l; let ok = st_kernel_copy_analyzer(kernel, side, &l, &r, 8000); let c = ok ? sign(l[...]) : "?"; if !side, c == "X", shape == nil { shape = l }; if side { post.append(c) } else { pre.append(c) } } }
                    done.signal()
                }
                Thread.detachNewThread { Thread.sleep(forTimeInterval: 1); if ms > 0 { self.stall(ms) } }
                var late: Listener?; let late2 = DispatchSemaphore(value: 0), mine = try own()
                Thread.detachNewThread { Thread.sleep(forTimeInterval: 3.5); late = try? Listener([mine]); late2.signal() }
                let r = Listener.record([both, alone], 7); done.wait(); late2.wait(); let l = late?.record(1.5) ?? [[]], after = engine.stats()
                print("MEASURED stall \(route.rawValue) \(frames), \(Int(ms)) ms: gaps \(after.discontinuities - before.discontinuities), overruns \(after.overruns - before.overruns), builds \(engine.currentInfo().builds - info.builds), lost: \(engine.missingSound().dropFirst(known).map(\.text))")
                print("MEASURED   player    \(picture(r[0][0]))"); print("MEASURED   engine in \(String(pre))"); print("MEASURED   engine out\(String(post))"); print("MEASURED   listener1 \(picture(r[0][1]))"); print("MEASURED   listener2 \(picture(r[1][0]))"); print("MEASURED   new one   \(picture(l[0]))   (after 7 s)")
                if let x = shape { var runs: [String] = [], n = 0; for i in 1..<x.count { if x[i] == 0 { n += 1; continue }; if n >= 4 { let from = max(0, i - n - 1), left = String(format: "%.3f", x[from]), right = String(format: "%.3f", x[i]); runs.append("\(n)@\(i - n) (\(left)|\(right))") }; n = 0 }; print("MEASURED   zeros in the engine's input, 8000 frames: \(runs.prefix(12).joined(separator: ", "))") }
                let own = r[0][1], s = spots(own[...]); if !s.isEmpty { print("MEASURED   spots \(s.count): \(s.prefix(14).map { "\($0)" }.joined(separator: " ")); steps at the end \(zip(s.suffix(13), s.suffix(12)).map { "\($1 - $0)" }.joined(separator: " "))") }
                both.stop(); alone.stop(); late?.stop()
            }
            engine.stopNow()
        }
        st_kernel_set_analyzer_enabled(kernel, false)
    }
    // PROBE-END
    /// Longer than the latency test itself. A virtual Mac loses a buffer now and then, so this tolerates a few,
    /// and 64 frames are only reported: such a machine cannot keep that up.
    func testH_DirectRouteOverTime() throws {
        func cpuTime() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
        let hiss = FileManager.default.temporaryDirectory.appendingPathComponent("hiss.wav"); try LatencyTest.noise(seconds: 110, rate: 48000).write(to: hiss); let a = try play(hiss); apply()
        for frames in [128, 64] {
            startActive(.init(bufferFrames: frames, route: .stream)); let c0 = cpuTime(); Thread.sleep(forTimeInterval: 8); let cpu = (cpuTime() - c0) / 8 * 100
            // The device's stream is exact but can go deaf after a dropout; the mix is not exact but reliable.
            let ears = [try Listener(groups: [[a], [own()]], bound: true), try Listener(groups: [[a], [own()]])]; listeners += ears; Thread.sleep(forTimeInterval: 1)
            let before = engine.stats(), r = Listener.record(ears, 25), after = engine.stats(), all = r.map { DelayAnalysis.compare(original: $0[0], played: $0[1], limit: 12000) }, c = all[0].damaged <= all[1].damaged ? all[0] : all[1]
            print("MEASURED direct route, \(frames) frames, 25 s: planned \(String(format: "%.1f", engine.currentInfo().addedMs)) ms, damaged \(all[0].damaged) (stream) and \(all[1].damaged) (mix) of \(c.compared), timestamp jumps \(after.discontinuities - before.discontinuities), overruns \(after.overruns - before.overruns), load \(String(format: "%.1f", after.load * 100)) %, lost \(engine.currentInfo().losses), engine CPU with guard \(String(format: "%.2f", cpu)) %, delays \(Set(c.delays).sorted().prefix(8))")
            // After a dropout in SawTone, macOS 26 can cut off the listeners as well, and they no longer prove anything.
            if frames == 128, after.discontinuities == before.discontinuities { XCTAssertLessThan(Double(c.damaged), Double(c.compared) * 0.02) }; ears.forEach { $0.stop() }; engine.stopNow()
        }
    }
    /// The test that users run themselves, shortened. Its result here says nothing about a real Mac's sound hardware.
    func testG_LatencyTest() throws {
        executionTimeAllowance = 180
        let done = expectation(description: "finished"), box = Outcome()
        LatencyTest(engine: engine, outputUID: nil, setups: [.init(route: .mix, frames: 512), .init(route: .mix, frames: 128), .init(route: .stream, frames: 128), .init(route: .split, frames: 256), .init(route: .split, frames: 64)], shortRun: 2, longRun: 5).run { e in
            switch e { case .progress: break; case .finished(let r): box.report = r; done.fulfill(); case .failed(let why): box.problem = why; done.fulfill() }
        }
        wait(for: [done], timeout: 120); XCTAssertNil(box.problem); let r = try XCTUnwrap(box.report); for l in r.text.split(separator: "\n") { print("MEASURED report | \(l)") }
        let standard = try XCTUnwrap(r.results.first); XCTAssertNil(standard.problem)
        // A dropout shifts the sound, so only a clean recording can be compared. A virtual Mac does not always give one.
        if let clean = r.results.first(where: { $0.setup.route == .mix && $0.isStable }) { XCTAssertEqual(clean.heardMs, clean.scheduledMs, accuracy: 15, "heard and planned delay agree") } else { print("MEASURED latency test: no clean recording on the standard route") }
    }
    private final class Outcome: @unchecked Sendable { var report: LatencyTest.Report?; var problem: String? }

    /// Without sound the engine lets go of the device, so the Mac can sleep, and continues with the next sound.
    func testE_PausesWhenNothingPlaysAndResumes() throws {
        func hardwareRuns() -> Bool { AudioObject(id: OutputDevice.systemDefault()!.id).get(kAudioDevicePropertyDeviceIsRunningSomewhere, default: UInt32(0)) != 0 }
        engine.idleAfter = 2; let first = try play(tone(1000)); XCTAssertGreaterThan(first, 0); apply(eq(6)); startActive(); Thread.sleep(forTimeInterval: 3); XCTAssertFalse(engine.currentInfo().idle, "keeps running while something plays")
        players.last?.terminate(); let quiet = Date(); wait("pause") { engine.currentInfo().idle }; let pausedAfter = Date().timeIntervalSince(quiet); wait("hardware released", 5) { !hardwareRuns() }
        let url = try tone(1000), p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); p.arguments = [url.path]; try p.run(); players.append(p)
        var began: Date?; wait("resume") { if began == nil, let o = AudioProcess.object(for: p.processIdentifier), AudioObject(id: o).get(kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) != 0 { began = Date() }; return began != nil && !engine.currentInfo().idle }
        let delay = Date().timeIntervalSince(try XCTUnwrap(began)); Thread.sleep(forTimeInterval: 0.5); XCTAssertEqual(engine.currentInfo().restarts, 0); let ears = try listen([XCTUnwrap(AudioProcess.object(for: p.processIdentifier)), own()]); expect(6, "gain") { let l = ears.levels(1000); return l[1] - l[0] }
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
            // Control without SawTone: does this device still play after its rate changed?
            setRate(other); let alone = try play(tone(1000)), control = try listen([alone]).levels(1000)[0]; players.last?.terminate(); setRate(d.sampleRate)
            guard control > -27, control < -25 else { notes.append("\(d.name): no sound at \(other) Hz even without SawTone (\(control) dB)"); continue }
            let a = try play(tone(1000)); apply(eq(6)); startActive(); setRate(other); wait("engine at \(other) Hz") { engine.currentInfo().sampleRate == other && engine.currentInfo().state == .active }; Thread.sleep(forTimeInterval: 1)
            let g = try lastingGain(6, [a, own()]); print("MEASURED sample rate change on \(d.name): \(d.sampleRate) -> \(other) Hz, +6 dB band -> \(String(format: "%+.3f", g)) dB, missing \(engine.missingSound().map(\.text))"); XCTAssertEqual(g, 6, accuracy: 0.05, "\(engine.stats()); \(engine.currentInfo())"); engine.stopNow(); setRate(d.sampleRate); return
        }
        print("MEASURED sample rate change: not testable here: \(notes.joined(separator: "; "))"); throw XCTSkip(notes.joined(separator: "; "))
    }

    // MARK: The packaged app (SAWTONE_APP points at the .app taken from the DMG)

    private func launchPackagedApp(_ change: (inout Configuration) -> Void) throws -> Process {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["SAWTONE_APP"], "SAWTONE_APP is not set"), folder = FileManager.default.temporaryDirectory.appendingPathComponent("packaged-\(UUID().uuidString)")
        var c = Configuration(); c.sound = eq(12); c.master.limiter.enabled = false; change(&c); ConfigurationStore(folder: folder).saveNow(c)
        let p = Process(), env = ProcessInfo.processInfo.environment; p.executableURL = URL(fileURLWithPath: path + "/Contents/MacOS/SawTone"); p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.environment = ["HOME": env["HOME"] ?? "", "USER": env["USER"] ?? "", "TMPDIR": env["TMPDIR"] ?? "", "PATH": "/usr/bin:/bin", "SAWTONE_DATA_DIR": folder.path]; try p.run(); players.append(p); return p
    }
    /// Waits until the app's own output carries the tone at the expected gain.
    private func expectGain(_ target: Double, source: AudioObjectID, app: Process, _ what: String) throws {
        wait("\(what): audio object") { AudioProcess.object(for: app.processIdentifier) != nil }
        let g = try lastingGain(target, [source, XCTUnwrap(AudioProcess.object(for: app.processIdentifier))])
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
