//  ProcessTap.swift — one Core Audio process tap (macOS 14.4+).
import CoreAudio
import Foundation

/// Owns a tap. The tap — and with it the muting of the original audio — disappears when this object is
/// destroyed or when the SONORA process ends for any reason, so a crash can never leave the Mac silent.
final class ProcessTap {
    enum Target: Equatable {
        case everythingExcept([AudioObjectID])
        case only([AudioObjectID])
    }
    let id: AudioObjectID
    let uuid: UUID
    private(set) var target: Target
    private(set) var mute: CATapMuteBehavior
    private var description: CATapDescription

    init(_ target: Target, mute: CATapMuteBehavior, name: String) throws {
        let d: CATapDescription
        switch target {
        case .everythingExcept(let p): d = CATapDescription(stereoGlobalTapButExcludeProcesses: p)
        case .only(let p): d = CATapDescription(stereoMixdownOfProcesses: p)
        }
        d.uuid = UUID(); d.name = name; d.isPrivate = true; d.muteBehavior = mute
        var tap = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(d, &tap)
        guard status == noErr, tap != kAudioObjectUnknown else { throw SonoraError("macOS refused to create an audio tap", status) }
        id = tap; uuid = d.uuid; description = d; self.target = target; self.mute = mute
    }
    deinit { AudioHardwareDestroyProcessTap(id) }

    /// Changes the tapped processes or the mute behaviour of a live tap without interrupting audio.
    func update(target newTarget: Target? = nil, mute newMute: CATapMuteBehavior? = nil) -> Bool {
        let t = newTarget ?? target, m = newMute ?? mute
        if t == target && m == mute { return true }
        switch t { case .everythingExcept(let p), .only(let p): description.processes = p }
        description.muteBehavior = m
        let status = AudioObject(id: id).setObject(kAudioTapPropertyDescription, description)
        guard status == noErr else { Log.engine.error("tap update failed: \(status.fourCC, privacy: .public)"); return false }
        target = t; mute = m
        return true
    }

    var format: AudioStreamBasicDescription? { AudioObject(id: id).get(kAudioTapPropertyFormat, default: AudioStreamBasicDescription()) }
}
