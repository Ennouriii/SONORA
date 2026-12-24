//  SoundGuard.swift — notices when the engine stops receiving an app that is still playing.
//
//  On macOS 26 a tap can go deaf: it delivers zeros, or only part of the sound, for one app or for all of them, for
//  minutes or for good (see also developer.apple.com/forums/thread/825780). Callbacks, timestamps and clocks all look
//  normal, and because the original is muted, the app would be silent. A stutter of 50 ms in that app can be enough,
//  most of all with the short routes and small buffers.
//
//  The guard listens through a second, unmuted tap on a device of its own and compares how much energy arrives on both
//  ways. That tap can go deaf as well, but renewing it is inaudible. The guard never keeps or plays any sound.
import CoreAudio
import Foundation

/// The decision, free of Core Audio. Both inputs are energies that only ever grow, in full-scale seconds.
struct LossDetector {
    enum Finding: Equatable { case fine, soundIsMissing, referenceIsDeaf, bothAreQuiet }
    private typealias Sample = (time: Double, heard: Double, reference: Double)
    private var history: [Sample] = []
    private var suspicious = 0
    private var lastHeard = 0.0, lastReference = 0.0

    mutating func reset() { history = []; suspicious = 0 }

    /// A complete loss shows after about 0.7 s, the loss of one of two equally loud apps or of a fifth of the
    /// sound within a few seconds, and a quiet app as soon as the louder ones pause.
    mutating func add(time: Double, heard: Double, reference: Double) -> Finding {
        if history.isEmpty { lastHeard = time; lastReference = time }
        if let l = history.last { if heard - l.heard > 1e-9 { lastHeard = time }; if reference - l.reference > 1e-9 { lastReference = time } }
        history.append((time, heard, reference))
        while history.count > 2, history[1].time <= time - 4.35 { history.removeFirst() }
        suspicious = isMissing(0.4, 0.7, time) || isMissing(2, 0.8, time) || isMissing(4, 0.9, time) ? suspicious + 1 : 0
        if suspicious >= 2 { return .soundIsMissing }
        if time - lastReference > 3 { return time - lastHeard < 1 ? .referenceIsDeaf : time - lastHeard > 10 ? .bothAreQuiet : .fine }
        return .fine
    }
    /// Compares `seconds` of the reference, ending 0.1 s ago, with what was heard from 0.2 s before that until now. This
    /// covers the different delays of the two ways, so sound that starts, stops or pulses is never taken for a loss.
    private func isMissing(_ seconds: Double, _ share: Double, _ now: Double) -> Bool {
        func last(_ ago: Double) -> Sample? { history.last { $0.time <= now - ago + 0.05 } }
        guard let first = last(seconds + 0.3), let from = last(seconds + 0.1), let to = last(0.1), let end = history.last else { return false }
        let wanted = to.reference - from.reference
        return wanted > 1e-7 * seconds && end.heard - first.heard < share * wanted  // below -70 dBFS nobody can tell
    }
}

/// Measures the energy of everything the engine should be receiving.
final class LevelReference {
    private let tap: ProcessTap, device: AggregateDevice, meter: OpaquePointer, rate: Double
    private var proc: AudioDeviceIOProcID?

    init(_ target: ProcessTap.Target, output: OutputDevice? = nil, frames: Int = 2048) throws {
        tap = try ProcessTap(target, mute: .unmuted, name: "SONORA guard")
        device = try AggregateDevice(output: output, taps: [tap], driftCompensation: output != nil)
        device.setBufferFrames(frames)                // it is in no hurry, and fewer callbacks cost less
        rate = max(device.sampleRate, 8000)
        meter = sn_meter_create(Int32(device.hardwareInputStreams))
        let status = AudioDeviceCreateIOProcID(device.id, sn_meter_proc, UnsafeMutableRawPointer(meter), &proc)
        guard status == noErr, proc != nil else { throw SonoraError("The sound guard could not listen", status) }
    }
    deinit {
        if let proc { AudioDeviceStop(device.id, proc); AudioDeviceDestroyIOProcID(device.id, proc) }
        sn_meter_destroy(meter)
    }
    func start() -> OSStatus { AudioDeviceStart(device.id, proc) }
    func stop() { AudioDeviceStop(device.id, proc) }
    func update(_ target: ProcessTap.Target) -> Bool { tap.update(target: target) }
    var energy: Double { sn_meter_energy(meter) / rate }
}
