//  Configuration.swift — the complete persisted document and its schema history.
import Foundation

struct AppMixSettings: Codable, Hashable {
    enum Processing: String, Codable, CaseIterable, Identifiable {
        case main       // main EQ and effects
        case preset     // its own preset instead of the main sound
        case direct     // volume only
        case excluded   // SawTone does not touch this app at all
        var id: String { rawValue }
    }
    var name: String
    var gain = 0.0
    var muted = false
    var processing = Processing.main
    var presetID: UUID?
    static let gainRange = -60.0...12.0
    var isDefault: Bool { gain == 0 && !muted && processing == .main }
}

struct DeviceProfile: Codable, Hashable {
    var name: String
    var transport: String
    var sound: SoundProfile
    var gain: Double
    var autoLoad = true
    var savedAt = Date()
}

/// How sound gets from the apps to the output device.
enum CaptureRoute: String, Codable, CaseIterable, Hashable {
    case mix        // macOS mixes everything for us; capture and playback in one aggregate device
    case stream     // tap on the output device's own stream; capture and playback in one aggregate device
    case split      // the same tap captured on its own, and the output device played directly
}

/// The fastest settings that ran without a fault on one output device, found by the latency test.
struct LatencySetup: Codable, Hashable {
    var route: CaptureRoute
    var frames: Int
    var unreportedMs = 0.0                      // delay measured in the audio, minus what macOS reports for this route
}

struct AppSettings: Codable, Hashable {
    enum Appearance: String, Codable, CaseIterable { case dark, light, system }
    enum Quality: String, Codable, CaseIterable { case efficient, standard, high }
    struct Analyzer: Codable, Hashable {
        var enabled = true, showPre = false, showPost = true, peakHold = true, overlayOnCurve = true
        var fftSize = 4096, refreshRate = 30, smoothing = 0.6
        static let fftSizes = [1024, 2048, 4096, 8192, 16384]
        static let refreshRates = [15, 24, 30, 60]
    }
    struct Shortcut: Codable, Hashable { var keyCode: UInt32; var modifiers: UInt32; var label: String }

    var engineEnabled = true
    var startMinimized = false
    var menuBarOnly = false
    var outputUID: String?                      // nil follows the macOS default output
    var bufferFrames = 512
    var latencySetups: [String: LatencySetup] = [:]     // by device UID; other devices use `bufferFrames`
    var quality = Quality.standard
    var lowCPU = false
    var analyzer = Analyzer()
    var autoDeviceProfiles = true
    var automationEnabled = true
    var notifications = false
    var appearance = Appearance.dark
    var shortcuts: [String: Shortcut] = [:]
    var defaultPresetID: UUID?
    var latencyAsked: [String] = []             // device UIDs for which the offer to set up low latency was answered
    static let bufferSizes = [64, 128, 256, 512, 1024, 2048]
}

struct Configuration: Codable, Equatable {
    static let currentVersion = 3
    var schemaVersion = Configuration.currentVersion
    var sound = SoundProfile()
    var master = MasterSettings()
    var bypass = false
    var activePresetID: UUID?
    var settings = AppSettings()
    var presets = FactoryPresets.all
    var deviceProfiles: [String: DeviceProfile] = [:]
    var apps: [String: AppMixSettings] = [:]
    var rules: [AutomationRule] = []
    var headphones: [HeadphoneProfile] = []
    var headphoneByOutput: [String: HeadphoneSelection] = [:]       // by device key

    /// See `SoundProfile.separate`. Device profiles did not store which preset they came from, but its EQ tells.
    mutating func separatePresetEffects() {
        if let p = presets.first(where: { $0.id == activePresetID }) { sound.separate(p) }
        for (key, d) in deviceProfiles { if let p = presets.first(where: { $0.eq == d.sound.eq }) { deviceProfiles[key]?.sound.separate(p) } }
    }
}

/// Upgrades raw JSON one schema version at a time.
///
/// v1 (pre-release builds): `sound.eq` stored parallel `gains` / `frequencies` arrays with no Q or
/// per-band enable, and `master.volume` was linear.
/// v2: ten full band objects per channel; `master.gain` in dB.
/// v3: effects that came with a preset are kept apart from the user's own (`separatePresetEffects`); plugins are gone.
enum ConfigurationMigrator {
    static func version(of json: [String: Any]) -> Int { json["schemaVersion"] as? Int ?? 1 }

    static func migrate(_ json: [String: Any]) throws -> [String: Any] {
        var j = json
        let v = version(of: j)
        guard v <= Configuration.currentVersion else { throw SawToneError("The configuration was written by a newer version of SawTone (schema \(v)).") }
        if v < 2 { j = v1to2(j) }
        j["schemaVersion"] = Configuration.currentVersion
        return j
    }

    private static func v1to2(_ json: [String: Any]) -> [String: Any] {
        var j = json
        func upgradeEQ(_ eq: [String: Any]) -> [String: Any] {
            guard eq["left"] == nil, let gains = eq["gains"] as? [Double] else { return eq }
            // Go through the current model, so every field exists: presets live in an array, which defaults cannot fill in.
            var upgraded = EQSettings(gains: gains, frequencies: eq["frequencies"] as? [Double], preamp: eq["preamp"] as? Double ?? 0)
            upgraded.enabled = eq["enabled"] as? Bool ?? true
            guard let data = try? JSONEncoder().encode(upgraded), let out = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return eq }
            return out
        }
        if var sound = j["sound"] as? [String: Any], let eq = sound["eq"] as? [String: Any] { sound["eq"] = upgradeEQ(eq); j["sound"] = sound }
        if let presets = j["presets"] as? [[String: Any]] {
            j["presets"] = presets.map { p in var p = p; if let eq = p["eq"] as? [String: Any] { p["eq"] = upgradeEQ(eq) }; return p }
        }
        if var m = j["master"] as? [String: Any], let v = m["volume"] as? Double {
            m["volume"] = nil; m["gain"] = v <= 0.001 ? MasterSettings.floor : 20 * log10(min(v, 1)); j["master"] = m
        }
        return j
    }
}

/// Decodes stored JSON on top of a default value, so keys added in later builds need no migration.
enum JSONMerge {
    static func decode<T: Codable>(_ type: T.Type, from stored: [String: Any], defaults: T) throws -> T {
        let base = try JSONSerialization.jsonObject(with: JSONEncoder().encode(defaults)) as? [String: Any] ?? [:]
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: merge(base, stored)))
    }
    private static func merge(_ base: [String: Any], _ over: [String: Any]) -> [String: Any] {
        base.merging(over) { a, b in
            if let a = a as? [String: Any], let b = b as? [String: Any] { return merge(a, b) }
            return b is NSNull ? a : b
        }
    }
}
