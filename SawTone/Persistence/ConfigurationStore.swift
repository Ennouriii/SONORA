//  ConfigurationStore.swift — ~/Library/Application Support/SawTone/, atomic writes, rolling backups.
import Foundation

final class ConfigurationStore: @unchecked Sendable {
    enum Outcome: Equatable { case fresh, loaded, migrated(from: Int), recovered(String) }

    let folder: URL
    var file: URL { folder.appendingPathComponent("configuration.json") }
    var backups: URL { folder.appendingPathComponent("Backups", isDirectory: true) }
    var impulses: URL { folder.appendingPathComponent("Impulse Responses", isDirectory: true) }
    private let queue = DispatchQueue(label: "sawtone.persistence", qos: .utility)
    private var pending: DispatchWorkItem?
    /// Whether this launch brought over the settings of SONORA.
    private(set) var movedIn = false

    static var defaultFolder: URL {
        if let override = ProcessInfo.processInfo.environment["SAWTONE_DATA_DIR"] { return URL(fileURLWithPath: override, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SawTone", isDirectory: true)
    }

    /// Where this app kept its data before version 1.1.1, when it was called SONORA.
    static var previousFolder: URL { defaultFolder.deletingLastPathComponent().appendingPathComponent("SONORA", isDirectory: true) }

    /// On the first launch everything in `previous` is copied. The old folder stays as it is.
    init(folder: URL = ConfigurationStore.defaultFolder, previous: URL? = nil) {
        self.folder = folder
        let fm = FileManager.default
        if let previous, !fm.fileExists(atPath: folder.path), fm.fileExists(atPath: previous.appendingPathComponent("configuration.json").path) {
            try? fm.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try fm.copyItem(at: previous, to: folder); movedIn = true } catch { try? fm.removeItem(at: folder) }
        }
        for dir in [folder, backups, impulses] { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    }

    func load() -> (Configuration, Outcome) {
        guard FileManager.default.fileExists(atPath: file.path) else { return (Configuration(), .fresh) }
        do {
            let (config, from) = try read(file)
            return (config, from == Configuration.currentVersion ? .loaded : .migrated(from: from))
        } catch {
            // Keep the unreadable file for inspection, then try the newest good backup.
            _ = try? backup(label: "unreadable")
            for candidate in availableBackups() where !candidate.lastPathComponent.contains("unreadable") {
                if let (config, _) = try? read(candidate) { return (config, .recovered("Settings could not be read and were restored from \(candidate.lastPathComponent).")) }
            }
            return (Configuration(), .recovered("Settings could not be read (\(error.localizedDescription)) and were reset. The old file is in Backups."))
        }
    }

    /// Reads any supported schema version. Files that need migrating are backed up first.
    func read(_ url: URL) throws -> (Configuration, Int) {
        guard let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else { throw SawToneError("Not a SawTone configuration.") }
        let version = ConfigurationMigrator.version(of: json)
        if version < Configuration.currentVersion, url == file { _ = try backup(label: "schema-v\(version)") }
        let migrated = try ConfigurationMigrator.migrate(json)
        guard migrated["sound"] is [String: Any] || migrated["settings"] is [String: Any] else { throw SawToneError("Not a SawTone configuration.") }
        var config = try JSONMerge.decode(Configuration.self, from: migrated, defaults: Configuration())
        if version < 3 { config.separatePresetEffects() }
        config.sound.eq = config.sound.eq.validated()
        for i in config.presets.indices { config.presets[i].eq = config.presets[i].eq.validated() }
        return (config, version)
    }

    func save(_ config: Configuration) {
        queue.async { [self] in
            pending?.cancel()
            let work = DispatchWorkItem { [self] in try? write(config, to: file) }
            pending = work
            queue.asyncAfter(deadline: .now() + 0.4, execute: work)
        }
    }
    func saveNow(_ config: Configuration) { queue.sync { pending?.cancel(); pending = nil; try? write(config, to: file) } }

    func write(_ config: Configuration, to url: URL) throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(config).write(to: url, options: .atomic)
    }

    @discardableResult func backup(label: String) throws -> URL {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmmss-SSS"
        let url = backups.appendingPathComponent("\(f.string(from: Date()))-\(label).json")
        try FileManager.default.copyItem(at: file, to: url)
        for old in availableBackups().dropFirst(20) { try? FileManager.default.removeItem(at: old) }
        return url
    }
    func availableBackups() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
