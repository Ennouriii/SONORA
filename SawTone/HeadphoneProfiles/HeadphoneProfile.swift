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
    var model: HeadphoneModel { .init(id: id, name: name, source: source) }
}

/// A headphone model to choose from. Of the thousands in the app only the chosen one is ever read completely.
struct HeadphoneModel: Identifiable, Hashable {
    let id: UUID
    let name: String
    let source: String
}

/// Read-only profiles shipped in the app: Resources/Headphones.txt, made by scripts/make-headphones.py. The first line
/// names the origin, then follows one line per model: name, source, preamp, filters, and an ID if it has a fixed one.
struct HeadphoneDatabase {
    private(set) var license = ""
    private(set) var models: [HeadphoneModel] = []
    private var lines: [UUID: Substring] = [:]

    static let bundled = HeadphoneDatabase(Bundle.main.url(forResource: "Headphones", withExtension: "txt").flatMap { try? Data(contentsOf: $0) }.map { String(decoding: $0, as: UTF8.self) } ?? "")

    init(_ text: String) {
        let all = text.utf8.split(separator: UInt8(ascii: "\n"))
        license = all.first.map { String(Substring($0)) } ?? ""
        models.reserveCapacity(all.count); lines.reserveCapacity(all.count)
        for line in all.dropFirst() {
            let f = Self.fields(line)
            guard f.count >= 4 else { continue }
            let id = f.count > 4 ? UUID(uuidString: String(f[4])) ?? Self.id(f[0]) : Self.id(f[0])
            models.append(.init(id: id, name: String(f[0]), source: String(f[1]))); lines[id] = Substring(line)
        }
    }
    private static func fields(_ line: Substring.UTF8View) -> [Substring] { line.split(separator: UInt8(ascii: "\t"), omittingEmptySubsequences: false).map { Substring($0) } }

    func profile(_ id: UUID) -> HeadphoneProfile? {
        let kinds: [Character: CorrectionFilter.Kind] = ["P": .peaking, "L": .lowShelf, "H": .highShelf]
        guard let line = lines[id] else { return nil }
        let f = Self.fields(line.utf8)
        guard let preamp = Double(f[2]) else { return nil }
        let filters = f[3].split(separator: " ").compactMap { word -> CorrectionFilter? in
            let v = word.dropFirst().split(separator: ",").compactMap { Double($0) }
            guard v.count == 3, let letter = word.first, let kind = kinds[letter] else { return nil }
            return .init(kind: kind, frequency: v[0], gain: v[1], q: v[2])
        }
        return HeadphoneProfile(id: id, name: String(f[0]), source: "\(f[1]), AutoEQ", preamp: preamp, filters: filters)
    }
    /// The same in every version, as long as the model keeps its name.
    private static func id(_ name: Substring) -> UUID {
        var h: (UInt64, UInt64) = (0xcbf29ce484222325, 0x84222325cbf29ce4)
        for byte in name.utf8 { h.0 = (h.0 ^ UInt64(byte)) &* 0x100000001b3; h.1 = (h.1 &+ h.0) &* 0x9E3779B97F4A7C15 }
        return withUnsafeBytes(of: (h.0.bigEndian, h.1.bigEndian)) { UUID(uuid: $0.load(as: uuid_t.self)) }
    }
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
