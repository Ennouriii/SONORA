//  HeadphoneProfile.swift — correction profiles, AutoEQ import, bundled database.
import Foundation

struct CorrectionFilter: Codable, Hashable {
    enum Kind: String, Codable, CaseIterable { case peaking = "PK", lowShelf = "LSC", highShelf = "HSC" }
    var kind: Kind
    var frequency: Double, gain: Double, q: Double
}

struct HeadphoneProfile: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var source: String
    var preamp: Double
    var filters: [CorrectionFilter]
}

/// Read-only profiles shipped in the app. Each entry keeps the attribution of its measurement source.
struct HeadphoneDatabase: Codable {
    var version: Int
    var license: String
    var profiles: [HeadphoneProfile]

    static let bundled: HeadphoneDatabase = {
        guard let url = Bundle.main.url(forResource: "HeadphoneDatabase", withExtension: "json"), let data = try? Data(contentsOf: url),
              let db = try? JSONDecoder().decode(HeadphoneDatabase.self, from: data) else { return .init(version: 1, license: "", profiles: []) }
        return db
    }()
}

/// Parses the "ParametricEQ.txt" / "FixedBandEQ.txt" format produced by AutoEQ (also Equalizer APO):
///
///     Preamp: -6.2 dB
///     Filter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.70
enum AutoEQParser {
    static func parse(_ text: String, name: String, source: String = "Imported") throws -> HeadphoneProfile {
        if text.contains("GraphicEQ:") { throw SawToneError("This is an AutoEQ GraphicEQ file. SawTone reads ParametricEQ.txt and FixedBandEQ.txt files.") }
        var preamp = 0.0
        var filters: [CorrectionFilter] = []
        for (number, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces), upper = line.uppercased()
            if line.isEmpty || line.hasPrefix("#") { continue }
            if upper.hasPrefix("PREAMP:") {
                guard let v = value(after: "PREAMP:", in: upper) else { throw SawToneError("Line \(number + 1): the preamp value is not a number.") }
                preamp = v
            } else if upper.hasPrefix("FILTER") {
                let words = upper.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                if words.contains("OFF") { continue }
                guard let kind = words.compactMap(kind).first else { throw SawToneError("Line \(number + 1): unsupported filter type. Supported: PK, LSC, HSC.") }
                guard let f = value(after: " FC", in: upper), let g = value(after: " GAIN", in: upper) else { throw SawToneError("Line \(number + 1): frequency or gain is missing.") }
                let q = value(after: " Q", in: upper) ?? 0.707
                guard (10...24_000).contains(f), (-40...40).contains(g), (0.05...50).contains(q) else { throw SawToneError("Line \(number + 1): a value is out of range.") }
                filters.append(.init(kind: kind, frequency: f, gain: g, q: q))
            }
        }
        guard !filters.isEmpty else { throw SawToneError("No filters found. SawTone reads AutoEQ ParametricEQ.txt files.") }
        guard filters.count <= Int(ST_MAX_CORRECTION) else { throw SawToneError("The profile has \(filters.count) filters; the maximum is \(ST_MAX_CORRECTION).") }
        return HeadphoneProfile(name: name, source: source, preamp: min(max(preamp, -40), 12), filters: filters)
    }

    static func export(_ p: HeadphoneProfile) -> String {
        (["Preamp: \(String(format: "%.1f", p.preamp)) dB"] + p.filters.enumerated().map {
            "Filter \($0 + 1): ON \($1.kind.rawValue) Fc \(String(format: "%.0f", $1.frequency)) Hz Gain \(String(format: "%.1f", $1.gain)) dB Q \(String(format: "%.2f", $1.q))"
        }).joined(separator: "\n") + "\n"
    }

    private static func kind(_ word: String) -> CorrectionFilter.Kind? {
        switch word { case "PK", "PEQ": .peaking; case "LSC", "LS", "LSQ": .lowShelf; case "HSC", "HS", "HSQ": .highShelf; default: nil }
    }
    private static func value(after key: String, in line: String) -> Double? {
        guard let r = line.range(of: key) else { return nil }
        let rest = line[r.upperBound...].drop { $0 == " " || $0 == "\t" || $0 == ":" }
        return Double(rest.prefix { $0.isNumber || "+-.E".contains($0) })
    }
}
