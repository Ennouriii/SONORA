//  Preset.swift — preset model, factory library and pure library operations.
import Foundation

struct Preset: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var eq: EQSettings
    var effects: EffectsSettings?
    var spatial: SpatialSettings?
    var factoryKey: String?
    var isFactory: Bool { factoryKey != nil }
}

/// The file format used for import/export.
struct PresetFile: Codable {
    static let format = "sawtone-presets"
    /// Files from SONORA, the name of this app before version 1.1.1. Their content is the same.
    static let formats = [format, "sonora-presets"]
    var format = PresetFile.format
    var version = 2
    var presets: [Preset]
}

enum FactoryPresets {
    static let all: [Preset] = [
        make("Flat", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        make("Bass Boost", [6, 5.5, 4, 2, 0, 0, 0, 0, 0, 0], preamp: -7),
        make("Deep Bass", [9, 6, 2, -1, -1.5, 0, 0, 0, 0, 0], q: [0.8, 0.9, 1, 1, 1, 1, 1, 1, 1, 1], preamp: -9.5),
        make("Rock", [4, 3, 2, 0, -1.5, -1, 1, 2.5, 3.5, 3.5], preamp: -4),
        make("Metal", [4, 3.5, 1, -1.5, -3, -1, 2, 3.5, 4, 3], preamp: -4.5),
        make("Jazz", [2.5, 2, 1, 1.5, -1, -1, 0, 1.5, 2, 2.5], preamp: -3),
        make("Classical", [2, 1.5, 0, 0, 0, 0, -0.5, 1, 2, 2.5], preamp: -2.5),
        make("Acoustic", [2, 2, 2.5, 1, 1, 0.5, 1.5, 2, 2, 1.5], preamp: -3.5),
        make("Pop", [-0.5, 1, 2.5, 2, 0.5, -0.5, 0.5, 1.5, 2, 2], preamp: -3),
        make("Electronic", [5, 4.5, 1.5, 0, -1.5, 0.5, 0.5, 1.5, 3.5, 4], preamp: -5),
        make("Vocal", [-3, -2.5, -1, 0.5, 2, 3, 3, 2, 0.5, -1], preamp: -4),
        make("Podcast", [-8, -4, 0, -1, 0.5, 2, 3.5, 2.5, 0, -2], preamp: -4) { fx, _ in
            fx.voice = .init(enabled: true, highPass: 80, presence: 2.5)
            fx.compressor = .init(enabled: true, threshold: -20, ratio: 2.5, attack: 8, release: 150, makeup: 3)
        },
        make("Movie", [4, 3, 1, 0, -0.5, 1, 2, 1.5, 1, 1.5], preamp: -4) { fx, _ in fx.clarity = .init(enabled: true, amount: 0.3) },
        make("Gaming", [3, 2, 0, -1, -0.5, 1, 3, 4, 3, 2], preamp: -4.5) { _, sp in
            sp.enabled = true; sp.width = 1.2; sp.surround = 0.2
        },
        make("Night Listening", [-4, -2, 0, 0, 1, 1.5, 2, 1.5, 0, 0], preamp: -2) { fx, _ in fx.night = .init(enabled: true, amount: 0.5) },
        make("Warm Sound", [2, 2.5, 3, 2, 1, 0, -1, -2, -2.5, -3], preamp: -3.5),
        make("Bright Sound", [-1, -1, -0.5, 0, 0, 0.5, 2, 3, 4, 4.5], preamp: -5),
        make("Studio Neutral", [0, 0, 0, -0.5, 0, 0, 0, 0.5, 0.5, 0], q: [0.7, 0.7, 0.7, 0.7, 0.7, 0.7, 0.7, 0.7, 0.7, 0.7])
    ]

    private static func make(_ name: String, _ gains: [Double], q: [Double]? = nil, preamp: Double = 0,
                             _ extra: ((inout EffectsSettings, inout SpatialSettings) -> Void)? = nil) -> Preset {
        var fx = EffectsSettings(), sp = SpatialSettings()
        extra?(&fx, &sp)
        let key = name.lowercased().replacingOccurrences(of: " ", with: "-")
        return Preset(id: stableID(key), name: name, eq: EQSettings(gains: gains, q: q, preamp: preamp), effects: fx, spatial: sp, factoryKey: key)
    }

    /// Factory presets keep the same identity across launches, so rules and app profiles can point at them.
    private static func stableID(_ key: String) -> UUID {
        var h: [UInt64] = [0xcbf29ce484222325, 0x84222325cbf29ce4]
        for (i, byte) in key.utf8.enumerated() { h[i % 2] = (h[i % 2] ^ UInt64(byte)) &* 0x100000001b3; h[1 - i % 2] = h[1 - i % 2] &+ h[i % 2] }
        let hex = String(format: "%016llx%016llx", h[0], h[1])
        let c = Array(hex)
        return UUID(uuidString: "\(String(c[0..<8]))-\(String(c[8..<12]))-5\(String(c[13..<16]))-a\(String(c[17..<20]))-\(String(c[20..<32]))")!
    }
}

enum PresetLibrary {
    static func uniqueName(_ wanted: String, in presets: [Preset], excluding id: UUID? = nil) -> String {
        let base = wanted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled" : wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        let taken = Set(presets.filter { $0.id != id }.map { $0.name.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0.lowercased()) }!
    }

    /// Puts factory presets back to their original state and order; custom presets are untouched.
    static func restoringFactory(_ presets: [Preset]) -> [Preset] { FactoryPresets.all + presets.filter { !$0.isFactory } }

    static func export(_ presets: [Preset]) throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(PresetFile(presets: presets))
    }

    /// Imported presets always become custom presets with fresh identities and validated values.
    static func importing(_ data: Data, into existing: [Preset]) throws -> [Preset] {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any], PresetFile.formats.contains(raw["format"] as? String ?? "") else { throw SawToneError("This is not a SawTone preset file.") }
        guard let version = raw["version"] as? Int, version <= 2 else { throw SawToneError("This preset file was made by a newer version of SawTone.") }
        let items = raw["presets"] as? [[String: Any]] ?? []
        guard !items.isEmpty else { throw SawToneError("The file contains no presets.") }
        var result: [Preset] = []
        for item in items {
            let eq = item["eq"] as? [String: Any] ?? [:]
            guard (eq["left"] as? [Any])?.count == EQBand.count else { throw SawToneError("“\(item["name"] as? String ?? "Unnamed")” does not have ten EQ bands.") }
            var template = Preset(name: "Imported", eq: EQSettings(), effects: item["effects"] == nil ? nil : EffectsSettings(), spatial: item["spatial"] == nil ? nil : SpatialSettings())
            template = try JSONMerge.decode(Preset.self, from: item, defaults: template)
            template.id = UUID(); template.factoryKey = nil; template.eq = template.eq.validated()
            template.name = uniqueName(template.name, in: existing + result)
            result.append(template)
        }
        return result
    }
}
