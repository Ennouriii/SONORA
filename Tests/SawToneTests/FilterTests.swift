import XCTest
@testable import SawTone

/// Runs audio through the shipping kernel and measures it.
final class KernelRig {
    let kernel: OpaquePointer = st_kernel_create()
    let rate: Double
    init(rate: Double = 48000) { self.rate = rate; st_kernel_prepare(kernel, rate, 4096); st_kernel_set_gate(kernel, true) }
    deinit { st_kernel_destroy(kernel) }
    func set(_ p: STParams, snap: Bool = true) { var p = p; st_kernel_set_params(kernel, &p); if snap { st_kernel_snap(kernel) } }
    func run(_ l: [Float], _ r: [Float], source: Int32 = 0, block: Int = 512) -> ([Float], [Float]) {
        var ol = [Float](repeating: 0, count: l.count), or = ol
        l.withUnsafeBufferPointer { l in r.withUnsafeBufferPointer { r in ol.withUnsafeMutableBufferPointer { ol in or.withUnsafeMutableBufferPointer { or in
            var at = 0
            while at < l.count { let n = min(block, l.count - at); var s = STSourceBuffer(left: l.baseAddress! + at, right: r.baseAddress! + at, stride: 1, source: source); st_kernel_process(kernel, &s, 1, ol.baseAddress! + at, or.baseAddress! + at, Int32(n)); at += n }
        } } } }
        return (ol, or)
    }
}
func sine(_ f: Double, _ amp: Double = 0.02, rate: Double = 48000, seconds: Double = 0.8) -> [Float] { (0..<Int(rate * seconds)).map { Float(amp * sin(2 * .pi * f * Double($0) / rate)) } }
/// Amplitude of one frequency in dB relative to `reference`, ignoring the first part of the signal.
func level(_ x: [Float], _ f: Double, rate: Double = 48000, reference: Double = 0.02, from: Double = 0.4) -> Double {
    let s = Int(Double(x.count) * from), n = x.count - s; var a = 0.0, b = 0.0, w = 0.0
    for i in 0..<n { let h = 0.5 - 0.5 * cos(2 * .pi * Double(i) / Double(n)), t = 2 * .pi * f * Double(i) / rate; a += h * Double(x[s + i]) * cos(t); b += h * Double(x[s + i]) * sin(t); w += h }
    return 20 * log10(max(2 * (a * a + b * b).squareRoot() / w / reference, 1e-9))
}
func params(_ sound: SoundProfile = .init(), master: MasterSettings = .init(), bypass: Bool = false, headphone: HeadphoneProfile? = nil, sources: [KernelParameters.Source] = []) -> STParams {
    KernelParameters.build(sound: sound, master: master, bypass: bypass, headphone: headphone, sources: sources)
}

final class FilterTests: XCTestCase {
    func testPeakingCoefficientsMatchCookbook() {
        // Reference values computed independently from the RBJ formulae: f0 1 kHz, +6 dB, Q 1, 48 kHz.
        let c = st_biquad_design(ST_FILTER_PEAKING, 1000, 6, 1, 48000)
        let w = 2 * Double.pi * 1000 / 48000, alpha = sin(w) / 2, A = pow(10, 6.0 / 40)
        XCTAssertEqual(c.b0, (1 + alpha * A) / (1 + alpha / A), accuracy: 1e-12); XCTAssertEqual(c.b1, -2 * cos(w) / (1 + alpha / A), accuracy: 1e-12)
        XCTAssertEqual(c.b2, (1 - alpha * A) / (1 + alpha / A), accuracy: 1e-12); XCTAssertEqual(c.a2, (1 - alpha / A) / (1 + alpha / A), accuracy: 1e-12)
    }
    func testEveryBandHitsItsFrequencyAndGain() {
        for rate in [44100.0, 48000, 96000] { for i in 0..<10 { for gain in [-24.0, -5, 7, 24] {
            var s = SoundProfile(); s.eq.left[i].gain = gain
            let rig = KernelRig(rate: rate), f = s.eq.left[i].frequency; rig.set(params(s, master: noLimiter))
            let x = sine(f, rate: rate); let (l, r) = rig.run(x, x)
            XCTAssertEqual(level(l, f, rate: rate), gain, accuracy: 0.03, "band \(i) at \(rate)"); XCTAssertEqual(level(r, f, rate: rate), gain, accuracy: 0.03)
        } } }
    }
    func testDrawnCurveEqualsMeasuredAudio() {
        var s = SoundProfile(); let g: [Double] = [6, -4, 3, 9, -12, 5, -3, 8, -6, 4], q: [Double] = [1, 0.7, 2, 1, 4, 0.5, 1.4, 3, 1, 0.8]
        for i in 0..<10 { s.eq.update(i, channel: .left) { $0.gain = g[i]; $0.q = q[i]; $0.enabled = i != 6 } }
        let f: [Double] = [25, 90, 333, 777, 1500, 3100, 6000, 11000, 18000], curve = FrequencyResponse.combined(s.eq, at: f, sampleRate: 48000)
        for (i, hz) in f.enumerated() { let rig = KernelRig(); rig.set(params(s, master: noLimiter)); let x = sine(hz); XCTAssertEqual(level(rig.run(x, x).0, hz), curve[i], accuracy: 0.03, "\(hz) Hz") }
    }
    func testCustomFrequency() {
        var s = SoundProfile(); s.eq.update(4, channel: .left) { $0.frequency = 733; $0.gain = 9; $0.q = 6 }
        let g = FrequencyResponse.grid(4000), r = FrequencyResponse.combined(s.eq, at: g, sampleRate: 48000), peak = r.indices.max { r[$0] < r[$1] }!
        XCTAssertEqual(g[peak], 733, accuracy: 2); XCTAssertEqual(r[peak], 9, accuracy: 0.01)
    }
    func testHigherQIsNarrower() {
        func width(_ q: Double) -> Double { let c = st_biquad_design(ST_FILTER_PEAKING, 1000, 12, q, 48000); let inside = stride(from: 50.0, to: 8000, by: 1).filter { st_biquad_magnitude_db(c, $0, 48000) > 6 }; return inside.last! - inside.first! }
        XCTAssertEqual(width(5), 200, accuracy: 5); XCTAssertGreaterThan(width(0.5), width(1)); XCTAssertGreaterThan(width(1), width(4)); XCTAssertGreaterThan(width(4), width(10))
    }
    func testBandAndEqualizerSwitches() {
        var s = SoundProfile(); s.eq.update(5, channel: .left) { $0.gain = 12; $0.enabled = false }
        let x = sine(1000), rig = KernelRig(); rig.set(params(s, master: noLimiter)); XCTAssertEqual(level(rig.run(x, x).0, 1000), 0, accuracy: 0.001)
        s.eq.update(5, channel: .left) { $0.enabled = true }; rig.set(params(s, master: noLimiter)); XCTAssertEqual(level(rig.run(x, x).0, 1000), 12, accuracy: 0.03)
        s.eq.enabled = false; rig.set(params(s, master: noLimiter)); XCTAssertEqual(level(rig.run(x, x).0, 1000), 0, accuracy: 0.001)
    }
    func testChannelsAreIndependent() {
        var s = SoundProfile(); s.eq.linked = false; s.eq.update(5, channel: .left) { $0.gain = 10 }; s.eq.update(5, channel: .right) { $0.gain = -10 }
        let rig = KernelRig(); rig.set(params(s, master: noLimiter)); let x = sine(1000), (l, r) = rig.run(x, x)
        XCTAssertEqual(level(l, 1000), 10, accuracy: 0.03); XCTAssertEqual(level(r, 1000), -10, accuracy: 0.03)
        let (_, silent) = rig.run(x, [Float](repeating: 0, count: x.count)); XCTAssertLessThan(silent.suffix(10_000).map(abs).max()!, 1e-8)
    }
    func testBandsAboveNyquistAreClamped() {
        var s = SoundProfile(); s.eq.update(9, channel: .left) { $0.frequency = 20000; $0.gain = 12 }
        let rig = KernelRig(rate: 16000); rig.set(params(s)); let (l, _) = rig.run(sine(500, 0.1, rate: 16000), sine(500, 0.1, rate: 16000)); XCTAssertTrue(l.allSatisfy { $0.isFinite && abs($0) <= 1 })
    }
    func testClippingProtection() {
        var s = SoundProfile(); s.eq.update(5, channel: .left) { $0.gain = 24 }; let rig = KernelRig(); rig.set(params(s)); let x = sine(1000, 0.9), (l, r) = rig.run(x, x)
        XCTAssertLessThanOrEqual((l + r).map(abs).max()!, Float(pow(10, -0.3 / 20)) + 1e-6); var m = STMeters(); st_kernel_read_meters(rig.kernel, &m); XCTAssertEqual(m.clippedSamples, 0); XCTAssertGreaterThan(m.limiterReductionDb, 15)
    }
    func testProcessingBypassIsTransparent() {
        var s = SoundProfile(); s.eq.update(5, channel: .left) { $0.gain = 24 }; let rig = KernelRig(); rig.set(params(s, master: MasterSettings(gain: -30), bypass: true)); let x = sine(1000, 0.4); XCTAssertEqual(level(rig.run(x, x).0, 1000, reference: 0.4), 0, accuracy: 0.001)
    }
    func testMasterGainAndMute() {
        let rig = KernelRig(), x = sine(1000); rig.set(params(master: MasterSettings(gain: -12))); XCTAssertEqual(level(rig.run(x, x).0, 1000), -12, accuracy: 0.02)
        rig.set(params(master: MasterSettings(muted: true))); XCTAssertEqual(rig.run(x, x).0.map(abs).max()!, 0)
        rig.set(params(master: MasterSettings(gain: 9))); XCTAssertEqual(level(rig.run(x, x).0, 1000), 0, accuracy: 0.02, "boost must be ignored until it is allowed")
        rig.set(params(master: MasterSettings(gain: 9, allowBoost: true))); XCTAssertEqual(level(rig.run(x, x).0, 1000), 9, accuracy: 0.02)
    }
    func testApplicationSourcesUseTheirOwnPreset() {
        var main = SoundProfile(); main.eq.update(5, channel: .left) { $0.gain = 12 }
        let own = Preset(name: "Own", eq: EQSettings(gains: [0, 0, 0, 0, 0, -9, 0, 0, 0, 0])); let x = sine(1000)
        func run(_ s: AppMixSettings) -> Double { let rig = KernelRig(); rig.set(params(main, master: noLimiter, sources: [.init(index: 3, settings: s, preset: own)])); return level(rig.run(x, x, source: 3).0, 1000) }
        XCTAssertEqual(run(.init(name: "A", gain: -6)), 6, accuracy: 0.03); XCTAssertEqual(run(.init(name: "A", processing: .preset)), -9, accuracy: 0.03)
        XCTAssertEqual(run(.init(name: "A", gain: -3, processing: .direct)), -3, accuracy: 0.03); XCTAssertLessThan(run(.init(name: "A", muted: true)), -120)
    }
    func testHeadphoneCorrectionMatchesItsCurve() {
        let hp = HeadphoneDatabase.bundled.models.first { $0.name == "Sennheiser HD 650" }.flatMap { HeadphoneDatabase.bundled.profile($0.id) }!; var s = SoundProfile(); s.headphone = .init(enabled: true, profileID: hp.id)
        for f in [40.0, 300, 3000, 9000] { let rig = KernelRig(); rig.set(params(s, master: noLimiter, headphone: hp)); let x = sine(f); XCTAssertEqual(level(rig.run(x, x).0, f), FrequencyResponse.correction(hp, at: [f], sampleRate: 48000)[0], accuracy: 0.03) }
    }
    func testRenderPerformance() {
        var s = SoundProfile(); for i in 0..<10 { s.eq.update(i, channel: .left) { $0.gain = 3 } }
        let rig = KernelRig(); rig.set(params(s)); let x = sine(440, 0.2, seconds: 10); let start = Date(); _ = rig.run(x, x); let load = Date().timeIntervalSince(start) / 10
        print("MEASURED EQ + limiter load: \(String(format: "%.3f", load * 100)) % of one core at 48 kHz"); XCTAssertLessThan(load, 0.05)
    }
    private var noLimiter: MasterSettings { MasterSettings(limiter: LimiterSettings(enabled: false)) }
}

final class SpectrumTests: XCTestCase {
    func testFullScaleSineReadsZeroDecibels() throws {
        let p = try XCTUnwrap(SpectrumProcessor(size: 4096)), f = 48000.0 / 4096 * 128, m = p.magnitudes(of: (0..<4096).map { Float(sin(2 * .pi * f * Double($0) / 48000)) })
        XCTAssertEqual(m.indices.max { m[$0] < m[$1] }, 128); XCTAssertEqual(20 * log10f(m[128]), 0, accuracy: 0.05)
        let g = FrequencyResponse.grid(180), r = SpectrumProcessor.resample(m, to: g, sampleRate: 48000, size: 4096), top = r.indices.max { r[$0] < r[$1] }!; XCTAssertEqual(g[top], f, accuracy: f * 0.05); XCTAssertLessThan(r[20], -80)
    }
}
