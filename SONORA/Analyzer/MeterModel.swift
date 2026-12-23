//  MeterModel.swift — polls the kernel's meters while a view that shows them is on screen.
import Foundation
import Observation
import QuartzCore

@MainActor @Observable
final class MeterModel {
    struct Channel: Equatable { var peak: Float = -90, rms: Float = -90, hold: Float = -90 }
    /// The only observed value, because a view appears with it. Everything else is read by `LiveView`s on each update.
    private(set) var isClipping = false
    @ObservationIgnored private(set) var output = [Channel(), Channel()]
    @ObservationIgnored private(set) var input = [Channel(), Channel()]
    @ObservationIgnored private(set) var limiterReduction: Float = 0
    @ObservationIgnored private(set) var compressorReduction: Float = 0
    @ObservationIgnored private(set) var levelerGain: Float = 0
    @ObservationIgnored private(set) var correlation: Float = 1
    @ObservationIgnored private(set) var sourceLevels: [Int: Float] = [:]

    @ObservationIgnored private let engine: SystemAudioEngine
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var views: [LiveView] = []
    @ObservationIgnored private var lastClip: UInt32 = 0
    @ObservationIgnored private var clippedAt: Date?
    @ObservationIgnored var rate = 30.0 { didSet { if oldValue != rate, timer != nil { stop(); startTimer() } } }

    init(engine: SystemAudioEngine) { self.engine = engine }
    func attach(_ v: LiveView) { views.append(v); if timer == nil { startTimer() } }
    func detach(_ v: LiveView) { views.removeAll { $0 === v }; if views.isEmpty { stop() } }
    var isRunning: Bool { timer != nil }
    @ObservationIgnored var onUpdate: (() -> Void)?
    private func stop() { timer?.invalidate(); timer = nil }
    private func startTimer() {
        let t = Timer(timeInterval: 1 / rate, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
        t.tolerance = 0.1 / rate
        RunLoop.main.add(t, forMode: .common); timer = t
    }

    func resetClip() { clippedAt = nil; isClipping = false }

    private func update() {
        var m = SNMeters()
        sn_kernel_read_meters(engine.kernel, &m)
        let fall = Float(24 / rate)
        func channel(_ old: Channel, _ peak: Float, _ rms: Float) -> Channel {
            let p = max(Self.db(peak), old.peak - fall, -90)
            return Channel(peak: p, rms: Self.db(rms), hold: max(p, old.hold - fall / 3, -90))
        }
        output = [channel(output[0], m.outputPeak.0, m.outputRMS.0), channel(output[1], m.outputPeak.1, m.outputRMS.1)]
        input = [channel(input[0], m.inputPeak.0, m.inputRMS.0), channel(input[1], m.inputPeak.1, m.inputRMS.1)]
        limiterReduction = max(m.limiterReductionDb, limiterReduction - fall, 0)
        compressorReduction = m.compressorReductionDb; levelerGain = m.levelerGainDb; correlation = m.correlation
        if m.clippedSamples != lastClip { if m.clippedSamples > lastClip { clippedAt = Date() }; lastClip = m.clippedSamples }
        let clipping = clippedAt.map { Date().timeIntervalSince($0) < 2 } ?? false
        if clipping != isClipping { isClipping = clipping }
        var levels: [Int: Float] = [:]
        for s in 1..<Int(SN_MAX_SOURCES) { let v = max(Self.db(sn_meters_source_peak(&m, Int32(s))), (sourceLevels[s] ?? -90) - fall); if v > -89 { levels[s] = v } }
        sourceLevels = levels
        onUpdate?()
        LiveView.refresh(views)
    }
    static func db(_ x: Float) -> Float { x > 0.0000316 ? 20 * log10f(x) : -90 }

    // MARK: Engine statistics, read at most once a second and only while something shows them

    /// Reading the statistics resets their peaks, so the latency test must be the only reader while it runs.
    @ObservationIgnored var statsArePaused = false
    @ObservationIgnored private var statsRead = 0.0
    @ObservationIgnored private var lastStats = SNIOStats()
    var stats: SNIOStats {
        let now = CACurrentMediaTime()
        if now - statsRead >= 1, !statsArePaused { statsRead = now; lastStats = engine.stats() }
        return lastStats
    }
    @ObservationIgnored private var cpuRead = (time: 0.0, used: 0.0)
    @ObservationIgnored private var lastCPU = 0.0
    /// CPU use of the whole app during the last second, in percent of one core.
    var processCPU: Double {
        let now = CACurrentMediaTime(), gap = now - cpuRead.time
        if gap >= 1 {
            let used = CPUTime.process()
            if gap < 5 { lastCPU = (used - cpuRead.used) / gap * 100 }      // a longer gap means that nobody was looking
            cpuRead = (now, used)
        }
        return lastCPU
    }
}

/// Seconds of processor time used so far.
enum CPUTime {
    static func process() -> Double {
        var r = rusage()
        getrusage(RUSAGE_SELF, &r)
        return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
    }
    /// The main thread, and Core Audio's own threads together.
    static func threads() -> (main: Double, audio: Double) {
        var list: thread_act_array_t?, count: mach_msg_type_number_t = 0, out = (main: 0.0, audio: 0.0)
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return out }
        defer { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride)) }
        for i in 0..<Int(count) {
            var info = thread_extended_info(), size = mach_msg_type_number_t(MemoryLayout<thread_extended_info_data_t>.size / MemoryLayout<integer_t>.size)
            let ok = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { thread_info(list[i], thread_flavor_t(THREAD_EXTENDED_INFO), $0, &size) } }
            if ok == KERN_SUCCESS {
                let name = withUnsafeBytes(of: info.pth_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }, seconds = Double(info.pth_user_time + info.pth_system_time) / 1e9
                if i == 0 { out.main = seconds }                             // the first thread of a task is its main thread
                else if name.localizedCaseInsensitiveContains("audio") { out.audio += seconds }
            }
            mach_port_deallocate(mach_task_self_, list[i])
        }
        return out
    }
}
