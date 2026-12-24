//  SoundModels.swift — the user-facing description of a sound: EQ, effects, spatial, channels.
import Foundation

// MARK: - Equalizer

struct EQBand: Codable, Hashable {
    var frequency: Double
    var gain: Double = 0
    var q: Double = 1
    var enabled = true

    static let defaultFrequencies: [Double] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let count = 10
    static let frequencyRange = 20.0...20_000.0
    static let gainRange = -24.0...24.0
    static let qRange = 0.1...10.0

    /// Clamps every field to its legal range; non-finite values fall back to defaults.
    func validated(index: Int) -> EQBand {
        func fix(_ v: Double, _ r: ClosedRange<Double>, _ d: Double) -> Double { v.isFinite ? min(max(v, r.lowerBound), r.upperBound) : d }
        return EQBand(frequency: fix(frequency, Self.frequencyRange, Self.defaultFrequencies[min(index, 9)]),
                      gain: fix(gain, Self.gainRange, 0), q: fix(q, Self.qRange, 1), enabled: enabled)
    }
}

enum StereoChannel: Int, Codable, CaseIterable, Identifiable {
    case left, right
    var id: Int { rawValue }
    var name: String { self == .left ? "Left" : "Right" }
}

/// Exactly ten bands per channel. While `linked`, both channels share the left bands.
struct EQSettings: Codable, Hashable {
    var enabled = true
    var preamp: Double = 0
    var linked = true
    var left = EQSettings.flatBands
    var right = EQSettings.flatBands

    static var flatBands: [EQBand] { EQBand.defaultFrequencies.map { EQBand(frequency: $0) } }
    static let preampRange = -24.0...12.0

    init() {}
    init(gains: [Double], q: [Double]? = nil, frequencies: [Double]? = nil, preamp: Double = 0) {
        for i in 0..<EQBand.count {
            left[i].gain = i < gains.count ? gains[i] : 0
            if let q, i < q.count { left[i].q = q[i] }
            if let frequencies, i < frequencies.count { left[i].frequency = frequencies[i] }
        }
        self.preamp = preamp
        right = left
        self = validated()
    }

    func bands(_ channel: StereoChannel) -> [EQBand] { linked || channel == .left ? left : right }

    mutating func update(_ index: Int, channel: StereoChannel, _ change: (inout EQBand) -> Void) {
        guard (0..<EQBand.count).contains(index) else { return }
        if linked || channel == .left { change(&left[index]); left[index] = left[index].validated(index: index) }
        if linked { right[index] = left[index] } else if channel == .right { change(&right[index]); right[index] = right[index].validated(index: index) }
    }

    mutating func copy(from source: StereoChannel) { if source == .left { right = left } else { left = right } }

    func validated() -> EQSettings {
        var out = self
        func ten(_ b: [EQBand]) -> [EQBand] {
            (0..<EQBand.count).map { ($0 < b.count ? b[$0] : EQBand(frequency: EQBand.defaultFrequencies[$0])).validated(index: $0) }
        }
        out.left = ten(left); out.right = linked ? out.left : ten(right)
        out.preamp = preamp.isFinite ? min(max(preamp, Self.preampRange.lowerBound), Self.preampRange.upperBound) : 0
        return out
    }
}

// MARK: - Effects

struct EffectsSettings: Codable, Hashable {
    struct Bass: Codable, Hashable { var enabled = false; var gain = 6.0; var frequency = 90.0 }
    struct Clarity: Codable, Hashable { var enabled = false; var amount = 0.5 }
    struct Treble: Codable, Hashable { var enabled = false; var gain = 4.0; var frequency = 8000.0 }
    struct Loudness: Codable, Hashable { var enabled = false; var amount = 0.6 }
    struct Compressor: Codable, Hashable { var enabled = false; var threshold = -18.0; var ratio = 3.0; var attack = 10.0; var release = 120.0; var makeup = 3.0 }
    struct Leveler: Codable, Hashable { var enabled = false; var target = -18.0; var speed = 0.4; var maxGain = 12.0 }
    struct Night: Codable, Hashable { var enabled = false; var amount = 0.5 }
    struct Voice: Codable, Hashable { var enabled = false; var highPass = 100.0; var presence = 4.0 }
    struct Stereo: Codable, Hashable { var enabled = false; var midGain = 0.0; var sideGain = 0.0; var monoBass = 0.0 }

    var bass = Bass(), clarity = Clarity(), treble = Treble(), loudness = Loudness()
    var compressor = Compressor(), leveler = Leveler(), night = Night(), voice = Voice(), stereo = Stereo()

    var activeNames: [String] {
        let all: [(Bool, String)] = [(leveler.enabled, "Auto Level"), (bass.enabled, "Bass Boost"), (clarity.enabled, "Clarity"), (treble.enabled, "Treble"), (loudness.enabled, "Loudness"),
                                     (voice.enabled, "Voice"), (compressor.enabled, "Compressor"), (night.enabled, "Night Mode"), (stereo.enabled, "Stereo")]
        return all.filter(\.0).map(\.1)
    }
}

struct LimiterSettings: Codable, Hashable { var enabled = true; var ceiling = -0.3; var release = 80.0 }

struct SpatialSettings: Codable, Hashable {
    enum Listening: String, Codable, CaseIterable { case headphones, speakers }
    var enabled = false
    var listening = Listening.headphones
    var width = 1.0, crossfeed = 0.0, surround = 0.0, ambience = 0.0
}

struct ChannelSettings: Codable, Hashable {
    enum Monitor: Int, Codable, CaseIterable { case stereo, left, right }
    var mono = false
    var balance = 0.0
    var linked = true
    var leftGain = 0.0, rightGain = 0.0
    var monitor = Monitor.stereo
    static let gainRange = -24.0...12.0

    mutating func setGain(_ gain: Double, for channel: StereoChannel) {
        if linked { leftGain = gain; rightGain = gain } else if channel == .left { leftGain = gain } else { rightGain = gain }
    }
}

// MARK: - Complete sound

struct HeadphoneSelection: Codable, Hashable { var enabled = false; var profileID: UUID? }
struct ConvolutionSettings: Codable, Hashable { var enabled = false; var fileName: String?; var mix = 1.0; var normalize = true }

/// Everything that shapes sound. Device profiles store one of these.
struct SoundProfile: Codable, Hashable {
    var eq = EQSettings()
    var effects = EffectsSettings()
    var spatial = SpatialSettings()
    var channels = ChannelSettings()
    var headphone = HeadphoneSelection()
    var convolution = ConvolutionSettings()

    mutating func apply(_ preset: Preset) {
        eq = preset.eq.validated()
        if let e = preset.effects { effects = e }
        if let s = preset.spatial { spatial = s }
    }
}

/// SawTone's own output stage. Independent of the macOS system volume.
struct MasterSettings: Codable, Hashable {
    var gain = 0.0
    var muted = false
    var allowBoost = false
    var limiter = LimiterSettings()
    static let floor = -60.0
    var maximum: Double { allowBoost ? 12 : 0 }
}

/// Maps the main volume knob to gain. The first three quarters are 0-100 % volume with a square-law
/// taper (50 % = -12 dB); the last quarter is boost from 0 to +12 dB.
enum VolumeKnob {
    static let unity = 0.75
    static let maximumBoost = 12.0
    static func gain(position p: Double) -> Double {
        if p >= unity { return (p - unity) / (1 - unity) * maximumBoost }
        return percentToGain(p / unity)
    }
    static func position(gain g: Double) -> Double { g > 0 ? unity + min(g / maximumBoost, 1) * (1 - unity) : gainToPercent(g) * unity }
    static func percentToGain(_ v: Double) -> Double { v <= 0.032 ? MasterSettings.floor : max(MasterSettings.floor, 40 * log10(min(v, 1))) }
    static func gainToPercent(_ g: Double) -> Double { g <= MasterSettings.floor ? 0 : min(pow(10, g / 40), 1) }
}
