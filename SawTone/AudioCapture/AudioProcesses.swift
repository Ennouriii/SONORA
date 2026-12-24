//  AudioProcesses.swift — finds processes that use audio and groups helpers under their application.
import AppKit
import CoreAudio
import Darwin

struct AudioProcess: Hashable {
    let object: AudioObjectID
    let pid: pid_t
    let bundleID: String
    let isPlaying: Bool

    static func all() -> [AudioProcess] {
        AudioObject.system.getArray(kAudioHardwarePropertyProcessObjectList, of: AudioObjectID(0)).compactMap { id in
            let o = AudioObject(id: id)
            guard let pid = o.get(kAudioProcessPropertyPID, default: pid_t(-1)), pid > 0 else { return nil }
            return AudioProcess(object: id, pid: pid, bundleID: o.getString(kAudioProcessPropertyBundleID) ?? "", isPlaying: (o.get(kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) ?? 0) != 0)
        }
    }

    static func object(for pid: pid_t) -> AudioObjectID? {
        var a = AudioObject.address(kAudioHardwarePropertyTranslatePIDToProcessObject), p = pid, out = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, UInt32(MemoryLayout<pid_t>.size), &p, &size, &out)
        return status == noErr && out != kAudioObjectUnknown ? out : nil
    }
}

/// An application as shown in the mixer: one or more audio processes.
struct AudioApp: Identifiable, Hashable {
    let id: String                              // bundle identifier, or process name when there is none
    let name: String
    let path: String?
    var processes: [AudioObjectID]
    var isPlaying: Bool
    var isBackground: Bool
}

enum AudioAppResolver {
    /// Safari plays audio from a WebKit helper that belongs to the system, not to Safari's bundle.
    private static let knownHelpers: [String: (String, String)] = ["com.apple.WebKit.GPU": ("com.apple.Safari", "Safari & web views"), "com.apple.WebKit.WebContent": ("com.apple.Safari", "Safari & web views")]

    /// Finding the application of a process reads its Info.plist from disk, so that happens once per process.
    private struct Key: Hashable { let object: AudioObjectID, pid: pid_t, bundleID: String }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [Key: AudioApp] = [:]

    static func group(_ processes: [AudioProcess], ownPID: pid_t = getpid()) -> [AudioApp] {
        lock.lock(); let before = known; lock.unlock()
        var apps: [String: AudioApp] = [:], now: [Key: AudioApp] = [:]
        for p in processes where p.pid != ownPID {
            let key = Key(object: p.object, pid: p.pid, bundleID: p.bundleID), r = before[key] ?? resolve(p)
            if r.path != nil { now[key] = r }               // the rest is cheap to look up, and may still be starting
            if var existing = apps[r.id] { existing.processes.append(p.object); existing.isPlaying = existing.isPlaying || p.isPlaying; apps[r.id] = existing }
            else { var r = r; r.processes = [p.object]; r.isPlaying = p.isPlaying; apps[r.id] = r }
        }
        lock.lock(); known = now; lock.unlock()             // processes that ended are forgotten
        return apps.values.map { var a = $0; a.processes.sort(); return a }.sorted { ($0.isBackground ? 1 : 0, $0.name.lowercased()) < ($1.isBackground ? 1 : 0, $1.name.lowercased()) }
    }

    private static func resolve(_ p: AudioProcess) -> AudioApp {
        if let (id, name) = knownHelpers[p.bundleID] {
            return AudioApp(id: id, name: name, path: NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path, processes: [], isPlaying: false, isBackground: false)
        }
        let path = executablePath(p.pid)
        if let bundlePath = path.flatMap(outermostApp), let bundle = Bundle(path: bundlePath), let id = bundle.bundleIdentifier {
            let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") ?? bundle.object(forInfoDictionaryKey: "CFBundleName")) as? String ?? URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
            return AudioApp(id: id, name: name, path: bundlePath, processes: [], isPlaying: false, isBackground: bundlePath.hasPrefix("/System/Library/CoreServices"))
        }
        let name = path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? (p.bundleID.isEmpty ? "Process \(p.pid)" : p.bundleID)
        return AudioApp(id: p.bundleID.isEmpty ? name : p.bundleID, name: name, path: nil, processes: [], isPlaying: false, isBackground: true)
    }

    static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }
    /// ".../Google Chrome.app/Contents/.../Google Chrome Helper.app/..." -> ".../Google Chrome.app"
    static func outermostApp(_ path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return nil }
        return String(path[..<r.lowerBound]) + ".app"
    }
}
