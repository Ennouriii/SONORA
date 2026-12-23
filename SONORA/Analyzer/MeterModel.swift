//  MeterModel.swift — polls the kernel's meters while a view needs them.
import Foundation
import Observation

@MainActor @Observable
final class MeterModel {
    struct Channel: Equatable { var peak: Float = -90, rms: Float = -90, hold: Float = -90 }
    private(set) var output = [Channel(), Channel()]
    private(set) var input = [Channel(), Channel()]
    private(set) var limiterReduction: Float = 0
    private(set) var compressorReduction: Float = 0
    private(set) var levelerGain: Float = 0
    private(set) var correlation: Float = 1
    private(set) var clippedAt: Date?
    private(set) var sourceLevels: [Int: Float] = [:]
    private(set) var stats = SNIOStats()
    private(set) var loadHistory: [Double] = []
    private(set) var processCPU = 0.0

    @ObservationIgnored private let engine: SystemAudioEngine
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var lastClip: UInt32 = 0
    @ObservationIgnored private var tick = 0
    @ObservationIgnored var rate = 30.0 { didSet { if oldValue != rate, timer != nil { stop(); startTimer() } } }

    init(engine: SystemAudioEngine) { self.engine = engine }
    func attach() { viewers += 1; if timer == nil { startTimer() } }
    func detach() { viewers = max(0, viewers - 1); if viewers == 0 { stop() } }
    var isRunning: Bool { timer != nil }
    @ObservationIgnored var onUpdate: (() -> Void)?
    private func stop() { timer?.invalidate(); timer = nil }
    private func startTimer() {
        let t = Timer(timeInterval: 1 / rate, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
        RunLoop.main.add(t, forMode: .common); timer = t
    }

    var isClipping: Bool { clippedAt.map { Date().timeIntervalSince($0) < 2 } ?? false }
    func resetClip() { clippedAt = nil }

    private func update() {
        onUpdate?()
        var m = SNMeters()
        sn_kernel_read_meters(engine.kernel, &m)
        let fall = Float(24 / rate)
        func channel(_ old: Channel, _ peak: Float, _ rms: Float) -> Channel {
            let p = max(Self.db(peak), old.peak - fall, -90)
            return Channel(peak: p, rms: Self.db(rms), hold: max(p, old.hold - fall / 3, -90))
        }
        let newOutput = [channel(output[0], m.outputPeak.0, m.outputRMS.0), channel(output[1], m.outputPeak.1, m.outputRMS.1)]
        let newInput = [channel(input[0], m.inputPeak.0, m.inputRMS.0), channel(input[1], m.inputPeak.1, m.inputRMS.1)]
        // Assigning an observed property redraws its views, so leave unchanged values alone.
        if newOutput != output { output = newOutput }
        if newInput != input { input = newInput }
        let limiting = max(m.limiterReductionDb, limiterReduction - fall, 0)
        if limiting != limiterReduction { limiterReduction = limiting }
        if m.compressorReductionDb != compressorReduction { compressorReduction = m.compressorReductionDb }
        if m.levelerGainDb != levelerGain { levelerGain = m.levelerGainDb }
        if m.correlation != correlation { correlation = m.correlation }
        if m.clippedSamples != lastClip { if m.clippedSamples > lastClip { clippedAt = Date() }; lastClip = m.clippedSamples }
        var levels: [Int: Float] = [:]
        for s in 1..<Int(SN_MAX_SOURCES) { let v = max(Self.db(sn_meters_source_peak(&m, Int32(s))), (sourceLevels[s] ?? -90) - fall); if v > -89 { levels[s] = v } }
        if levels != sourceLevels { sourceLevels = levels }
        tick += 1
        if tick % max(1, Int(rate / 4)) == 0 {
            stats = engine.stats()
            loadHistory.append(Double(stats.load) * 100); if loadHistory.count > 120 { loadHistory.removeFirst() }
            processCPU = Self.processCPUUsage()
        }
    }
    static func db(_ x: Float) -> Float { x > 0.0000316 ? 20 * log10f(x) : -90 }

    /// CPU use of the whole app, in percent of one core.
    nonisolated static func processCPUUsage() -> Double {
        var list: thread_act_array_t?, count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return 0 }
        defer { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride)) }
        var total = 0.0
        for i in 0..<Int(count) {
            var info = thread_basic_info(), size = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
            let ok = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { thread_info(list[i], thread_flavor_t(THREAD_BASIC_INFO), $0, &size) } }
            if ok == KERN_SUCCESS, info.flags & TH_FLAGS_IDLE == 0 { total += Double(info.cpu_usage) / Double(TH_USAGE_SCALE) * 100 }
            mach_port_deallocate(mach_task_self_, list[i])
        }
        return total
    }
}
