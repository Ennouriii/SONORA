//  SpectrumAnalyzer.swift — FFT of the audio the kernel actually captured and produced.
import Accelerate
import Foundation

/// Pure FFT-to-display conversion; unit-tested without audio hardware.
final class SpectrumProcessor {
    let size: Int
    private let dft: vDSP.FFT<DSPSplitComplex>
    private let window: [Float]
    private let scale: Float
    private var windowed: [Float], re: [Float], im: [Float], magnitudes: [Float]

    init?(size: Int) {
        guard size.nonzeroBitCount == 1, size >= 64, let f = vDSP.FFT(log2n: vDSP_Length(size.trailingZeroBitCount), radix: .radix2, ofType: DSPSplitComplex.self) else { return nil }
        self.size = size; dft = f
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        // vDSP's real FFT doubles amplitudes; a full-scale sine should read 0 dB through the window.
        scale = 1 / window.reduce(0, +)
        windowed = .init(repeating: 0, count: size); re = .init(repeating: 0, count: size / 2); im = re; magnitudes = re
    }

    /// Linear magnitudes for bins 0 ..< size/2. A full-scale sine centred on a bin yields 1.0.
    func magnitudes(of x: [Float]) -> [Float] {
        vDSP.multiply(x, window, result: &windowed)
        re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { i in
            var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
            windowed.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(size / 2)) }
            dft.forward(input: split, output: &split)
            split.imagp[0] = 0                  // packed Nyquist
            vDSP.absolute(split, result: &magnitudes)
        } }
        vDSP.multiply(scale, magnitudes, result: &magnitudes)
        return magnitudes
    }

    /// Peak level around each display frequency, interpolating where bins are sparser than the display.
    static func resample(_ m: [Float], to grid: [Double], sampleRate: Double, size: Int) -> [Float] {
        let hz = sampleRate / Double(size), last = m.count - 1
        return grid.indices.map { i in
            let f = grid[i], lo = i == 0 ? f : (grid[i - 1] * f).squareRoot(), hi = i == grid.count - 1 ? f : (grid[i + 1] * f).squareRoot()
            guard f < sampleRate / 2 else { return -120 }
            let a = lo / hz, b = hi / hz
            var v: Float
            if b - a < 1 {
                let x = min(f / hz, Double(last)), k = min(Int(x), last - 1)
                v = m[k] + Float(x - Double(k)) * (m[k + 1] - m[k])
            } else { v = 0; for k in max(0, Int(a.rounded(.up)))...min(last, max(Int(b), Int(a.rounded(.up)))) { v = max(v, m[k]) } }
            v = max(v, 1e-6)
            return 20 * log10f(v)
        }
    }
}

struct SpectrumFrame: Equatable {
    var left: [Float] = [], right: [Float] = [], peakLeft: [Float] = [], peakRight: [Float] = []
}

/// Drives the FFT at the chosen refresh rate while at least one view that shows it is on screen.
@MainActor
final class SpectrumAnalyzer {
    nonisolated static let grid = FrequencyResponse.grid(180)
    private(set) var pre = SpectrumFrame()
    private(set) var post = SpectrumFrame()

    private let kernel: OpaquePointer
    private let queue = DispatchQueue(label: "sawtone.analyzer", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var views: [LiveView] = [], sampleUsers = 0
    private var settings = AppSettings.Analyzer()
    private var lowCPU = false
    private var waiting: (SpectrumFrame?, SpectrumFrame?)?
    /// While meters run, a new frame waits for their next update, so the window redraws once for both.
    var metersAreRunning: () -> Bool = { false }
    func showWaitingFrame() {
        guard let (a, b) = waiting else { return }
        waiting = nil
        if let a, a != pre { pre = a }
        if let b, b != post { post = b }
        LiveView.refresh(views)
    }

    init(kernel: OpaquePointer) { self.kernel = kernel }

    func attach(_ v: LiveView) { views.append(v); if views.count == 1 { restart() } }
    func detach(_ v: LiveView) { views.removeAll { $0 === v }; if views.isEmpty { restart() } }
    /// The stereo field reads recent samples itself and needs no FFT.
    func useSamples(_ on: Bool) { sampleUsers += on ? 1 : -1; keepSamples() }
    private func keepSamples() { st_kernel_set_analyzer_enabled(kernel, sampleUsers > 0 || (!views.isEmpty && settings.enabled)) }
    func configure(_ s: AppSettings.Analyzer, lowCPU: Bool) {
        guard s != settings || lowCPU != self.lowCPU else { return }
        settings = s; self.lowCPU = lowCPU; restart()
    }

    private func restart() {
        timer?.cancel(); timer = nil
        keepSamples()
        guard !views.isEmpty, settings.enabled else { waiting = nil; pre = .init(); post = .init(); LiveView.refresh(views); return }
        let s = settings, size = lowCPU ? min(s.fftSize, 2048) : s.fftSize, rate = lowCPU ? min(s.refreshRate, 15) : s.refreshRate
        guard let worker = Worker(kernel: kernel, size: size, settings: s, interval: 1 / Double(rate)) else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.02, repeating: 1 / Double(rate), leeway: .milliseconds(4))
        t.setEventHandler { [weak self] in
            let (a, b) = worker.run()
            DispatchQueue.main.async { MainActor.assumeIsolated { guard let self, self.timer != nil else { return }; self.waiting = (a, b); if rate > 30 || !self.metersAreRunning() { self.showWaitingFrame() } } }
        }
        t.resume(); timer = t
    }

    private final class Worker: @unchecked Sendable {
        let kernel: OpaquePointer, processor: SpectrumProcessor, settings: AppSettings.Analyzer, interval: Double
        var l: [Float], r: [Float], frames = [SpectrumFrame(), SpectrumFrame()]
        init?(kernel: OpaquePointer, size: Int, settings: AppSettings.Analyzer, interval: Double) {
            guard let p = SpectrumProcessor(size: size) else { return nil }
            self.kernel = kernel; processor = p; self.settings = settings; self.interval = interval
            l = .init(repeating: 0, count: size); r = l
        }
        func run() -> (SpectrumFrame?, SpectrumFrame?) { (settings.showPre ? step(0) : nil, settings.showPost ? step(1) : nil) }
        func step(_ which: Int) -> SpectrumFrame? {
            guard st_kernel_copy_analyzer(kernel, which == 1, &l, &r, Int32(processor.size)) else { return nil }
            let fs = st_kernel_sample_rate(kernel)
            func spectrum(_ x: [Float]) -> [Float] { SpectrumProcessor.resample(processor.magnitudes(of: x), to: SpectrumAnalyzer.grid, sampleRate: fs, size: processor.size) }
            let nl = spectrum(l), nr = spectrum(r)
            var f = frames[which]
            f.left = smooth(f.left, nl); f.right = smooth(f.right, nr)
            f.peakLeft = settings.peakHold ? hold(f.peakLeft, f.left) : []; f.peakRight = settings.peakHold ? hold(f.peakRight, f.right) : []
            frames[which] = f
            return f
        }
        /// Fast attack, adjustable release.
        func smooth(_ old: [Float], _ new: [Float]) -> [Float] {
            guard old.count == new.count else { return new }
            let release = Float(exp(-interval / (0.02 + 0.6 * settings.smoothing)))
            var out = new
            for i in out.indices {
                let gap = old[i] - new[i]
                out[i] = new[i] + gap * (gap < 0 ? 0.3 : release)
            }
            return out
        }
        func hold(_ old: [Float], _ new: [Float]) -> [Float] {
            guard old.count == new.count else { return new }
            let fall = Float(8 * interval)      // dB per second
            return zip(old, new).map { max($0 - fall, $1) }
        }
    }
}
