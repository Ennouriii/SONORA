//  FrequencyResponse.swift — the drawn curve, computed from the coefficients the kernel runs.
import Foundation

enum FrequencyResponse {
    static let range = 20.0...20_000.0

    /// Log-spaced frequencies from 20 Hz to 20 kHz.
    static func grid(_ points: Int = 256) -> [Double] {
        (0..<points).map { range.lowerBound * pow(range.upperBound / range.lowerBound, Double($0) / Double(points - 1)) }
    }
    static func band(_ b: EQBand, at grid: [Double], sampleRate: Double) -> [Double] {
        guard b.enabled, b.gain != 0 else { return Array(repeating: 0, count: grid.count) }
        let c = st_biquad_design(ST_FILTER_PEAKING, b.frequency, b.gain, b.q, sampleRate)
        return grid.map { st_biquad_magnitude_db(c, min($0, sampleRate / 2), sampleRate) }
    }
    /// Serial filters multiply, so their dB responses add.
    static func combined(_ eq: EQSettings, channel: StereoChannel = .left, at grid: [Double], sampleRate: Double, includePreamp: Bool = true) -> [Double] {
        guard eq.enabled else { return Array(repeating: 0, count: grid.count) }
        var sum = Array(repeating: includePreamp ? eq.preamp : 0, count: grid.count)
        for b in eq.bands(channel) where b.enabled && b.gain != 0 {
            let r = band(b, at: grid, sampleRate: sampleRate)
            for i in sum.indices { sum[i] += r[i] }
        }
        return sum
    }
    static func correction(_ p: HeadphoneProfile, at grid: [Double], sampleRate: Double) -> [Double] {
        let cs = p.filters.map { st_biquad_design($0.kind.kernelType, $0.frequency, $0.gain, $0.q, sampleRate) }
        return grid.map { f in cs.reduce(p.preamp) { $0 + st_biquad_magnitude_db($1, f, sampleRate) } }
    }
    /// Preamp that keeps the EQ's loudest point at or below 0 dB.
    static func suggestedPreamp(_ eq: EQSettings, sampleRate: Double) -> Double {
        let g = grid(512)
        let peak = StereoChannel.allCases.flatMap { combined(eq, channel: $0, at: g, sampleRate: sampleRate, includePreamp: false) }.max() ?? 0
        return max(-24, min(0, -(peak * 10).rounded(.up) / 10))
    }
}
