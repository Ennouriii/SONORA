//  LatencyTest.swift — measures on this Mac how much delay each way of routing audio adds, and whether it runs cleanly.
//
//  A separate process (`afplay`, part of macOS) plays quiet noise. The engine captures and plays it like the sound of
//  any other app. A second capture device listens to both processes at once, on one clock, so the delay between the
//  original and SawTone's output is measured in the audio itself instead of being added up from reported numbers.
//  Faults are found the same way: SawTone's output, shifted by the delay, has to match the original everywhere.
import Accelerate
import AppKit
import CoreAudio
import Foundation

struct LatencyResult: Equatable, Sendable {
    var setup: LatencySetup
    var usedFrames = 0
    var problem: String?                        // why this setup could not be measured
    var heardMs = 0.0, heardMin = 0.0, heardMax = 0.0
    var scheduledMs = 0.0, spanMin = 0.0, spanMax = 0.0
    var gaps = 0, overruns = 0
    var damaged = 0, compared = 0               // pieces of 64 frames that differ from the original
    var load = 0.0, peakLoad = 0.0
    var seconds = 0.0
    var hardware = ""
    /// Whether the result comes from the device's own stream, which is exact to the frame. Otherwise macOS makes a mix for
    /// each process in blocks of its own, the comparison can be off by some buffers, and the larger value counts.
    var exact = false
    var soundLost = false
    var losses = 0                              // how often SawTone stopped receiving the test sound and had to reconnect
    var stutter: String?                        // what happened when the playing app stuttered on purpose
    var delayMs: Double { exact ? heardMs : max(heardMs, scheduledMs) }
    var isStable: Bool { problem == nil && compared > 0 && gaps == 0 && overruns == 0 && damaged == 0 && losses == 0 && peakLoad < 0.9 && heardMax - heardMin < 1 }
}

/// Compares two recordings that were made on one clock.
enum DelayAnalysis {
    struct Outcome: Equatable { var delays: [Int] = [], damaged = 0, compared = 0 }

    /// The shift, up to `limit` frames, at which `played` matches `original` best, and how well (1 is exact).
    static func delay(of played: ArraySlice<Float>, from original: ArraySlice<Float>, limit: Int) -> (frames: Int, match: Double) {
        let length = min(original.count, played.count - limit)
        guard length > 0 else { return (0, 0) }
        var score = [Float](repeating: 0, count: limit + 1)
        played.withUnsafeBufferPointer { p in original.withUnsafeBufferPointer { o in vDSP_conv(p.baseAddress!, 1, o.baseAddress!, 1, &score, 1, vDSP_Length(limit + 1), vDSP_Length(length)) } }
        var best: Float = 0, at: vDSP_Length = 0
        vDSP_maxvi(score, 1, &best, &at, vDSP_Length(limit + 1))
        let start = played.startIndex + Int(at)
        let a = vDSP.sumOfSquares(original.prefix(length)), b = vDSP.sumOfSquares(played[start..<start + length])
        return (Int(at), a > 0 && b > 0 ? Double(best) / Double(a * b).squareRoot() : 0)
    }

    /// The played sound may also seem to come up to `lead` frames early: macOS hands out the sound of each process in
    /// blocks of its own, and on a very short route that uncertainty is larger than the delay.
    static func compare(original: [Float], played: [Float], limit: Int, lead: Int = 2048, window: Int = 8192) -> Outcome {
        var out = Outcome()
        let count = min(original.count, played.count), piece = 64
        var from = lead
        while from + window + limit <= count {
            let (found, match) = delay(of: played[from - lead..<from + window + limit], from: original[from..<from + window], limit: limit + lead), shift = found - lead
            if match > 0.5 { out.delays.append(shift) }
            let a = original[from..<from + window], b = played[from + shift..<from + shift + window], power = vDSP.sumOfSquares(a)
            // The gain between the two, so that only the shape is compared.
            let gain = power > 0 ? vDSP.dot(a, b) / power : 0, usual = max(gain * gain * power / Float(window / piece), .leastNormalMagnitude)
            let rest = vDSP.subtract(b, vDSP.multiply(gain, a))
            for p in stride(from: 0, to: window, by: piece) {
                out.compared += 1
                if match < 0.5 || vDSP.sumOfSquares(rest[p..<p + piece]) > usual * 0.15 { out.damaged += 1 }
            }
            from += window
        }
        return out
    }
}

/// Runs on its own thread: every step waits for Core Audio.
final class LatencyTest: @unchecked Sendable {
    struct Report: Equatable, Sendable { var results: [LatencyResult] = []; var best: LatencyResult?, everyday: LatencyResult?; var deviceUID = "", deviceName = "", text = "" }
    /// `best` is the fastest setup that ran cleanly. `everyday` is the fastest with some reserve for a busy Mac.
    static let everydayFrames = 128
    enum Event: Sendable { case progress(Double, String), finished(Report), failed(String) }

    static let setups: [LatencySetup] = [
        .init(route: .mix, frames: 512), .init(route: .mix, frames: 128), .init(route: .mix, frames: 64),
        .init(route: .stream, frames: 256), .init(route: .stream, frames: 128), .init(route: .stream, frames: 64), .init(route: .stream, frames: 32),
        .init(route: .split, frames: 128), .init(route: .split, frames: 64), .init(route: .split, frames: 32)
    ]
    /// For the offer in the small window: about half a minute.
    static let quickSetups: [LatencySetup] = [.init(route: .mix, frames: 512), .init(route: .stream, frames: 128), .init(route: .split, frames: 128), .init(route: .stream, frames: 256)]
    private let engine: SystemAudioEngine
    private let outputUID: String?
    private let setups: [LatencySetup]
    private let shortRun: Double, longRun: Double
    private let lock = NSLock()
    private var cancelled = false
    private var player: Process?
    private var soundFile: URL?

    init(engine: SystemAudioEngine, outputUID: String?, setups: [LatencySetup] = LatencyTest.setups, shortRun: Double = 3, longRun: Double = 12) {
        self.engine = engine; self.outputUID = outputUID; self.setups = setups; self.shortRun = shortRun; self.longRun = longRun
    }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    /// The caller restores its own engine settings afterwards.
    func run(_ event: @escaping @Sendable (Event) -> Void) {
        let t = Thread { [self] in
            defer { player?.terminate(); player = nil; if let soundFile { try? FileManager.default.removeItem(at: soundFile) } }
            do { event(.finished(try measureAll { event(.progress($0, $1)) })) } catch { event(.failed(error.localizedDescription)) }
        }
        t.name = "SawTone latency test"; t.qualityOfService = .userInitiated; t.start()
    }

    // MARK: Steps

    private func measureAll(_ progress: (Double, String) -> Void) throws -> Report {
        progress(0, "Preparing")
        guard let device = outputUID.flatMap(OutputDevice.find) ?? OutputDevice.systemDefault() else { throw SawToneError("No output device is available.") }
        var sound = try startPlayer(rate: device.sampleRate)
        // Everything else plays past SawTone meanwhile, so that it cannot disturb the comparison.
        let otherSound = AudioProcess.all().contains { $0.object != sound && $0.pid != getpid() && $0.isPlaying }
        guard let own = AudioProcess.object(for: getpid()) else { throw SawToneError("SawTone is not registered with Core Audio yet.") }
        let exact = SystemAudioEngine.streamProblem(device) == nil

        /// Something else on the Mac can disturb one run, so a setup with one or two faults gets a second one.
        func attempt(_ s: LatencySetup, _ seconds: Double) throws -> [LatencyResult] {
            var tries = [try measure(s, sound, own, device, exact: exact, seconds: seconds)]
            if tries[0].soundLost {
                sound = try startPlayer(rate: device.sampleRate)
                tries.append(try measure(s, sound, own, device, exact: exact, seconds: seconds))
            } else if tries[0].problem == nil, !tries[0].isStable, tries[0].gaps + tries[0].overruns <= 2 {
                tries.append(try measure(s, sound, own, device, exact: exact, seconds: seconds))
            }
            return tries
        }

        var results: [LatencyResult] = []
        for (i, s) in setups.enumerated() {
            progress(Double(i) / Double(setups.count + 2), "\(s.route.title), \(s.frames) frames")
            let tries = try attempt(s, shortRun), r = tries[tries.count - 1]
            // The standard route comes first. If nothing at all can start, the other routes cannot either.
            if i == 0, r.usedFrames == 0, engine.currentInfo().state != .active { throw SawToneError("macOS has not let SawTone listen yet. If it is asking for permission, choose Allow. Otherwise allow SawTone under System Settings → Privacy & Security → Screen & System Audio Recording. Then measure again.") }
            results += tries
        }
        // The fastest clean one has to stay clean for longer. If it does not, the next one gets its chance.
        func confirm(from frames: Int, step: Int) throws -> LatencyResult? {
            for candidate in results.filter({ $0.isStable && $0.setup.frames >= frames }).sorted(by: { ($0.delayMs, $0.setup.route == .mix ? 0 : 1) < ($1.delayMs, $1.setup.route == .mix ? 0 : 1) }).prefix(5) {
                progress(Double(setups.count + step) / Double(setups.count + 2), "Checking \(candidate.setup.route.title.lowercased()), \(candidate.setup.frames) frames for longer")
                var r = try measure(candidate.setup, sound, own, device, exact: exact, seconds: longRun)
                if r.isStable { checkStutter(&r) }
                results.append(r)
                if r.isStable { return r }
            }
            return nil
        }
        let best = try confirm(from: 0, step: 0)
        let everyday = (best?.usedFrames ?? 0) >= Self.everydayFrames ? best : try confirm(from: Self.everydayFrames, step: 1)
        return Report(results: results, best: best, everyday: everyday, deviceUID: device.uid, deviceName: device.name, text: Self.text(results, best, everyday, device, otherSound: otherSound, missing: engine.missingSound()))
    }

    private func measure(_ setup: LatencySetup, _ sound: AudioObjectID, _ own: AudioObjectID, _ device: OutputDevice, exact: Bool, seconds: Double) throws -> LatencyResult {
        guard !isCancelled else { throw SawToneError("The measurement was stopped.") }
        var r = LatencyResult(setup: setup)
        let before = engine.currentInfo().builds
        engine.start(.init(outputUID: outputUID, bufferFrames: setup.frames, route: setup.route), plan: TapPlan(only: [sound]))
        let end = Date().addingTimeInterval(12)
        func ready() -> Bool { let i = engine.currentInfo(); return i.builds > before && i.state == .active }
        while !ready(), Date() < end, !isCancelled { Thread.sleep(forTimeInterval: 0.02) }
        let info = engine.currentInfo()
        guard ready() else {
            if info.permissionSuspect { throw SawToneError("SawTone receives no sound. Allow it under System Settings → Privacy & Security → Screen & System Audio Recording, then measure again.") }
            r.problem = "did not start"; return r
        }
        guard info.route == setup.route else { r.problem = info.routeProblem ?? "not possible on this device"; return r }
        r.usedFrames = info.bufferFrames
        Thread.sleep(forTimeInterval: 1)                            // the fade-in, and the clocks, settle
        // Two ways of listening, because each has a weakness: the device's own stream is exact to the frame but can go
        // deaf when something stutters, and the mix is reliable but its timing is not. A listener can miss sound, but it
        // cannot make up a perfect match, so one clean recording proves that the output was clean.
        // New ones each time: a listener that lives through a change of buffer size drifts, or hears nothing any more.
        let mix = try Listener([sound, own], on: device, stream: false, seconds: seconds + 1)
        let stream = exact ? try? Listener([sound, own], on: device, stream: true, seconds: seconds + 1) : nil
        Thread.sleep(forTimeInterval: 0.2)
        let received = st_kernel_non_silent_frames(engine.kernel), start = engine.stats(), then = engine.currentInfo()
        let recordings = Listener.record([stream, mix].compactMap { $0 }, seconds), stats = engine.stats()
        r.losses = engine.currentInfo().losses - then.losses
        r.gaps = Int(stats.discontinuities &- start.discontinuities); r.overruns = Int(stats.overruns &- start.overruns)
        r.load = Double(stats.load); r.peakLoad = Double(stats.peakLoad)
        let fixed = Double(st_kernel_latency_frames(engine.kernel))
        r.scheduledMs = (Double(stats.spanFrames) + fixed) / info.sampleRate * 1000
        r.spanMin = Double(stats.spanMin); r.spanMax = Double(stats.spanMax)
        let heard = recordings.map { ($0, DelayAnalysis.compare(original: $0.original, played: $0.played, limit: Int($0.rate * 0.25))) }
        guard let (tape, c) = heard.first(where: { $0.1.damaged == 0 && !$0.1.delays.isEmpty }) ?? heard.min(by: { $0.1.damaged < $1.1.damaged }) else { r.problem = "nothing was recorded"; return r }
        let delays = c.delays.sorted().map { Double($0) / tape.rate * 1000 }
        r.exact = tape.stream; r.seconds = Double(tape.original.count) / tape.rate
        r.damaged = c.damaged; r.compared = c.compared
        if !heard.contains(where: { $0.0.original.contains { $0 != 0 } }) {
            r.soundLost = true
            r.problem = "the test sound was not heard (player \(player?.isRunning == true ? "running" : "stopped"), SawTone received \(st_kernel_non_silent_frames(engine.kernel) - received) frames)"
        } else if delays.isEmpty { r.problem = tape.played.contains { $0 != 0 } ? "SawTone’s output did not match the test sound" : "SawTone’s output was silent" }
        else { r.heardMs = delays[delays.count / 2]; r.heardMin = delays[0]; r.heardMax = delays[delays.count - 1] }
        if engine.currentInfo().builds != then.builds { r.problem = r.losses > 0 ? "lost the test sound" : "had to reconnect during the measurement" }
        let answered = DispatchSemaphore(value: 0), box = Box()
        engine.describeHardware { box.text = $0; answered.signal() }
        if answered.wait(timeout: .now() + 2) == .success { r.hardware = box.text }
        return r
    }
    private final class Box: @unchecked Sendable { var text = "" }

    /// Holds the player up for a moment, as a busy Mac does with any app. On some routes macOS then stops delivering
    /// that app. SawTone has to notice and get it back without leaving the route.
    private func checkStutter(_ r: inout LatencyResult) {
        guard let pid = player?.processIdentifier, player?.isRunning == true else { return }
        func power(_ seconds: Double) -> Double { let e = engine.receivedEnergy(); Thread.sleep(forTimeInterval: seconds); return (engine.receivedEnergy() - e) / seconds }
        let usual = power(1), before = engine.currentInfo(); var slowest = 0.0
        for ms in [60, 200] {
            kill(pid, SIGSTOP); usleep(UInt32(ms) * 1000); kill(pid, SIGCONT)
            let began = Date(); Thread.sleep(forTimeInterval: 0.1)
            while power(0.4) < usual * 0.85 { if Date().timeIntervalSince(began) > 8 { r.problem = "lost the test sound after a stutter of the player"; return } }
            slowest = max(slowest, Date().timeIntervalSince(began) - 0.5)
            Thread.sleep(forTimeInterval: 1)
        }
        let after = engine.currentInfo(), lost = after.losses - before.losses
        if after.route != before.route || after.bufferFrames != before.bufferFrames { r.problem = "lost the test sound after a stutter of the player"; return }
        r.stutter = lost == 0 ? "the sound came back by itself" : "the sound went missing \(lost) of 2 times, SawTone had it back after \(String(format: "%.1f", slowest)) s"
    }

    /// Soft, low-passed noise: no part of it repeats, so its delay is unambiguous.
    private func startPlayer(rate: Double) throws -> AudioObjectID {
        player?.terminate()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sawtone-latency-test.wav")
        if soundFile == nil {
            let seconds = Double(setups.count) * (shortRun + 5) * 1.5 + 10 * (longRun + 5) + 20
            try Self.noise(seconds: Int(seconds), rate: Int(rate)).write(to: url); soundFile = url
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); p.arguments = [url.path]
        try p.run(); player = p
        let end = Date().addingTimeInterval(5)
        while Date() < end {
            if let o = AudioProcess.object(for: p.processIdentifier), (AudioObject(id: o).get(kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) ?? 0) != 0 { Thread.sleep(forTimeInterval: 0.3); return o }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw SawToneError("The test sound could not be played.")
    }
    static func noise(seconds: Int, rate: Int) -> Data {
        var random: UInt64 = 0x9E37_79B9_7F4A_7C15, low = 0.0, soft = 0.0, samples = [Int16](repeating: 0, count: seconds * rate)
        for i in samples.indices {
            random ^= random << 13; random ^= random >> 7; random ^= random << 17
            low += 0.2 * (Double(Int64(bitPattern: random)) / Double(Int64.max) - low)
            soft += 0.2 * (low - soft)                              // steep enough that a fraction of a frame makes no difference
            samples[i] = Int16(soft * 3000)
        }
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: "RIFF".utf8); put(UInt32(36 + samples.count * 2)); d.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        d.append(contentsOf: "data".utf8); put(UInt32(samples.count * 2)); samples.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

    // MARK: Listening

    private final class Listener {
        struct Recording { var original: [Float], played: [Float], rate: Double, stream: Bool }
        private let taps: [ProcessTap], device: AggregateDevice, recorder: OpaquePointer, stream: Bool
        private var proc: AudioDeviceIOProcID?
        let rate: Double

        init(_ processes: [AudioObjectID], on output: OutputDevice, stream: Bool, seconds: Double) throws {
            taps = try processes.map { try ProcessTap(.only([$0]), mute: .unmuted, name: "SawTone latency test", deviceUID: stream ? output.uid : nil) }
            self.stream = stream
            device = try AggregateDevice(output: output, taps: taps)
            rate = device.sampleRate
            recorder = st_recorder_create(Int32(device.hardwareInputStreams), Int32(processes.count), Int32(rate * seconds))
            var status = AudioDeviceCreateIOProcID(device.id, st_recorder_proc, UnsafeMutableRawPointer(recorder), &proc)
            if status == noErr, let proc { device.disableHardwareInputs(for: proc); status = AudioDeviceStart(device.id, proc) }
            guard status == noErr else { throw SawToneError("The measurement could not listen", status) }
        }
        deinit {
            if let proc { AudioDeviceStop(device.id, proc); AudioDeviceDestroyIOProcID(device.id, proc) }
            st_recorder_destroy(recorder)
        }
        static func record(_ all: [Listener], _ seconds: Double) -> [Recording] {
            all.forEach { st_recorder_rewind($0.recorder) }
            Thread.sleep(forTimeInterval: seconds)
            return all.map { l in
                let n = Int(st_recorder_frames(l.recorder))
                func track(_ t: Int32) -> [Float] { Array(UnsafeBufferPointer(start: st_recorder_track(l.recorder, t), count: n)) }
                return Recording(original: track(0), played: track(1), rate: l.rate, stream: l.stream)
            }
        }
    }

    // MARK: Report

    static func text(_ results: [LatencyResult], _ best: LatencyResult?, _ everyday: LatencyResult?, _ d: OutputDevice, otherSound: Bool, missing: [MissingSound] = []) -> String {
        func sysctl(_ name: String) -> String {
            var size = 0; sysctlbyname(name, nil, &size, nil, 0)
            var b = [CChar](repeating: 0, count: max(size, 1)); sysctlbyname(name, &b, &size, nil, 0); return String(cString: b)
        }
        func f(_ v: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", v) }
        func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s + " " : s + String(repeating: " ", count: n - s.count) }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        var lines = ["SawTone latency report", "Version \(version) · \(Date().formatted(date: .abbreviated, time: .shortened))", "Mac \(sysctl("hw.model")), \(sysctl("machdep.cpu.brand_string")), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
                     "Output \(d.name) (\(d.transport.name)), \(f(d.sampleRate / 1000)) kHz, reported device latency \(d.latencyFrames) frames", "Other apps were playing sound: \(otherSound ? "yes" : "no")", "",
                     "Heard: delay SawTone adds, measured in the audio\(results.contains { $0.usedFrames > 0 && !$0.exact } ? ". Rows marked ~ can be off by some buffers, so the larger of heard and planned counts" : ", exact to the frame"). Planned: the same delay according to macOS. Damaged: pieces of 64 frames that differ from the original. Lost: how often SawTone stopped receiving the sound and reconnected.", ""]
        lines.append([pad("Route", 9), pad("Buffer", 12), pad("Heard ms", 22), pad("Planned ms", 12), pad("Span frames", 16), pad("Gaps", 6), pad("Late", 6), pad("Lost", 6), pad("Damaged", 14), pad("Load avg/peak", 16), "Result"].joined())
        for r in results {
            var row = pad(r.setup.route.rawValue, 9) + pad(r.usedFrames == 0 || r.usedFrames == r.setup.frames ? "\(r.setup.frames)" : "\(r.setup.frames) → \(r.usedFrames)", 12)
            if r.usedFrames > 0 {
                row += pad("\(r.exact ? "" : "~")\(f(r.heardMs)) (\(f(r.heardMin))–\(f(r.heardMax)))", 22) + pad(f(r.scheduledMs), 12) + pad("\(f(r.spanMin, 0))–\(f(r.spanMax, 0))", 16)
                row += pad("\(r.gaps)", 6) + pad("\(r.overruns)", 6) + pad("\(r.losses)", 6) + pad("\(r.damaged) of \(r.compared)", 14) + pad("\(f(r.load * 100)) / \(f(r.peakLoad * 100)) %", 16)
            }
            lines.append(row + (r.problem ?? (r.isStable ? "clean, \(f(r.seconds, 0)) s" : "not clean, \(f(r.seconds, 0)) s")) + (r.stutter.map { "; after a stutter of the player \($0)" } ?? ""))
        }
        func line(_ name: String, _ r: LatencyResult) -> String { "\(name): \(r.setup.route.rawValue), \(r.usedFrames) frames, \(f(r.delayMs)) ms added by SawTone" }
        lines += ["", best.map { line("Fastest clean setup", $0) } ?? "No setup ran cleanly."] + (everyday.map { [line("Recommended for every day", $0)] } ?? []) + [""]
        lines.append("Sound that went missing since SawTone was opened (this test provokes it on purpose):" + (missing.isEmpty ? " none" : ""))
        lines += missing.map(\.text); lines += ["", "Values reported by macOS, in frames"]
        lines += results.filter { !$0.hardware.isEmpty }.map { "\($0.setup.route.rawValue) \($0.setup.frames): \($0.hardware)" }
        return lines.joined(separator: "\n") + "\n"
    }
}

extension CaptureRoute {
    var title: String { switch self { case .mix: "Standard route"; case .stream: "Direct route"; case .split: "Split route" } }
}
