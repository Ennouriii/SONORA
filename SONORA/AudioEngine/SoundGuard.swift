//  SoundGuard.swift — notices when the engine stops receiving an app that is still playing.
//
//  On macOS 26 a tap on the output device's own stream can lose an app for good after that app stuttered for a moment
//  (50 ms are enough). The tap goes on delivering the other apps, or zeros, so neither the callbacks nor the clock show
//  it, and because the original is muted the app would stay silent. The mix macOS makes of all processes does not have
//  this fault. The guard therefore listens to that mix as well, on a device of its own so that its larger safety margin
//  does not delay anything, and compares how much energy arrives on both ways. It never keeps or plays any sound.
import CoreAudio
import Foundation

/// The decision, free of Core Audio. Both inputs are energies that only ever grow, in full-scale seconds.
struct LossDetector {
    private var history: [(time: Double, heard: Double, reference: Double)] = []
    private var suspicious = 0

    mutating func reset() { history = []; suspicious = 0 }
    /// True when sound that is in the reference is missing in what was heard. A complete loss shows after about 0.6 s,
    /// the loss of one of two equally loud apps after about 2 s, and a quiet app as soon as the louder ones pause.
    mutating func add(time: Double, heard: Double, reference: Double) -> Bool {
        history.append((time, heard, reference))
        while history.count > 2, history[1].time <= time - 2.35 { history.removeFirst() }
        suspicious = isMissing(0.4, time) || isMissing(2, time) ? suspicious + 1 : 0
        return suspicious >= 2
    }
    /// Compares `seconds` of the reference, ending 0.1 s ago, with what was heard from 0.2 s before that until now. This
    /// covers the different delays of the two ways, so sound that starts, stops or pulses is never taken for a loss.
    private func isMissing(_ seconds: Double, _ now: Double) -> Bool {
        func last(_ ago: Double) -> (time: Double, heard: Double, reference: Double)? { history.last { $0.time <= now - ago + 0.05 } }
        guard let first = last(seconds + 0.3), let from = last(seconds + 0.1), let to = last(0.1), let end = history.last else { return false }
        let wanted = to.reference - from.reference
        return wanted > 1e-7 * seconds && end.heard - first.heard < 0.7 * wanted    // below -70 dBFS nobody can tell
    }
}

/// Measures the energy of everything the engine should be receiving, through the reliable but slower mix.
final class LevelReference {
    private let tap: ProcessTap, device: AggregateDevice, meter: OpaquePointer, rate: Double
    private var proc: AudioDeviceIOProcID?

    init(_ target: ProcessTap.Target) throws {
        tap = try ProcessTap(target, mute: .unmuted, name: "SONORA guard")
        device = try AggregateDevice(output: nil, taps: [tap], driftCompensation: false)
        device.setBufferFrames(512); rate = max(device.sampleRate, 8000)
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
