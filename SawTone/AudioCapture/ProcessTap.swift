//  ProcessTap.swift — one Core Audio process tap (macOS 14.4+).
import CoreAudio
import Foundation

/// Owns a tap. The tap — and with it the muting of the original audio — disappears when this object is
/// destroyed or when the SawTone process ends for any reason, so a crash can never leave the Mac silent.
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

    /// With `deviceUID` the tap reads that device's first output stream as it is, on the device's own clock.
    /// Without, macOS makes a stereo mix of everything the processes play, on any device.
    init(_ target: Target, mute: CATapMuteBehavior, name: String, deviceUID: String? = nil) throws {
        let d: CATapDescription
        switch (target, deviceUID) {
        case (.everythingExcept(let p), nil): d = CATapDescription(stereoGlobalTapButExcludeProcesses: p)
        case (.only(let p), nil): d = CATapDescription(stereoMixdownOfProcesses: p)
        case (.everythingExcept(let p), let uid?): d = CATapDescription(excludingProcesses: p, deviceUID: uid, stream: 0)
        case (.only(let p), let uid?): d = CATapDescription(processes: p, deviceUID: uid, stream: 0)
        }
        d.uuid = UUID(); d.name = name; d.isPrivate = true; d.muteBehavior = mute
        var tap = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(d, &tap)
        guard status == noErr, tap != kAudioObjectUnknown else { throw SawToneError("macOS refused to create an audio tap", status) }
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

    /// Makes a tap that has lost an app pick it up again. Costs a short click, so only for a tap that is known to be deaf.
    /// Neither the unchanged description nor another new tap has this effect.
    func reconnect() -> Bool { let m = mute; return update(mute: m == .unmuted ? .mutedWhenTapped : .unmuted) && update(mute: m) }

    var format: AudioStreamBasicDescription? { AudioObject(id: id).get(kAudioTapPropertyFormat, default: AudioStreamBasicDescription()) }
}
