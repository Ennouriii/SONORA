//  SoundGuard.swift — notices when macOS stops delivering an app that is still playing.
//
//  On macOS 26 an app that stutters for a moment can lose its connection to every tap that exists at that time, and
//  taps can also fall silent without a visible reason (developer.apple.com/forums/thread/825780). Callbacks, timestamps
//  and clocks go on as usual, and because the original is muted, nobody would hear that app any more.
//
//  A tap made afterwards does hear it. So when the sound drops suddenly, and now and then as a routine, the guard opens
//  a new, unmuted tap for a second or two and compares how much energy arrives there and at the engine. That is
//  inaudible, and nothing is kept or played.
//
//  After a moment in which the whole Mac was overloaded, a tap can also deliver every buffer with a piece missing, for
//  good. That crackles, and it can cost so little energy that a comparison shows nothing. The I/O callback counts such
//  holes. If the new tap has none, the engine's tap is damaged.
import CoreAudio
import Foundation

/// Decides when a check is worth it, from the energy the engine has received so far (in full-scale seconds).
struct SoundWatch {
    enum Reason { case silence, drop, routine, torn }
    static let floor = 1e-7                         // -70 dBFS: quieter than that, nobody can tell
    private var history: [(time: Double, heard: Double, holes: UInt32)] = []
    private var lastCheck: Double?
    private var began = -Double.infinity            // when that check started
    private var fell: Double?                       // the level before a drop that nothing has explained yet
    /// A tap can be deaf from the beginning, so silence after a start is looked into soon, then less and less often.
    private var silentWait = 1.5, eager = false
    private var goal: Double?                       // the level that the last repair has to bring back
    private var repaired: (time: Double, heard: Double, holes: UInt32)?
    /// Sound can have holes of its own, so checks that find nothing wrong with them become rare.
    private var tornWait = 0.3
    /// What the current check was about, and how many in a row had a useless reference.
    private var asked: Double?, unclear = 0
    /// Whether the last repair brought the sound back.
    private(set) var repairWorked = false

    /// For a new start. A repair can be one, and still has to prove itself.
    mutating func reset() { let old = self; self = SoundWatch(); goal = old.goal; repairWorked = old.repairWorked; eager = old.eager }
    /// A repair that fails leaves the sound as low as it was. That is not another drop, so it has to be looked for.
    mutating func repairStarts(level: Double) { goal = level; repaired = nil; repairWorked = false }
    /// Ten times a second, also during a check: whatever goes missing then is missing in the new tap as well, so it
    /// takes another check to find it. That is why a drop is remembered until the sound is back or was checked.
    mutating func add(time: Double, heard: Double, holes: UInt32 = 0, checking: Bool = false) -> Reason? {
        history.append((time, heard, holes)); if history.count > 14 { history.removeFirst() }
        let since = time - (lastCheck ?? time); if lastCheck == nil { lastCheck = time }
        if let goal {
            if let then = repaired {
                if time - then.time > 1 { repairWorked = (heard - then.heard) / (time - then.time) >= goal && holes &- then.holes < 4; if !repairWorked { fell = goal }; self.goal = nil }
            } else { repaired = (time, heard, holes) }
        }
        if !checking, since > tornWait, let from = history.first(where: { $0.time > time - 0.45 && $0.time >= lastCheck ?? 0 }), holes &- from.holes >= 4 { return .torn }
        guard history.count == 14 else { return nil }
        let a = history[0], b = history[10], c = history[13]
        let before = (b.heard - a.heard) / (b.time - a.time), now = (c.heard - b.heard) / (c.time - b.time)
        if let level = fell, now >= 0.9 * level { fell = nil }
        if fell == nil, a.time >= began, before > Self.floor, now < 0.8 * before { fell = before }
        if checking { return nil }
        if now < 1e-12 { return (fell != nil && since > 2) || since > silentWait ? .silence : nil }
        silentWait = 10
        if fell != nil, since > (eager ? 2 : 5) { return .drop }
        return now > Self.floor && since > (unclear > 0 ? 2 : 30) ? .routine : nil
    }
    mutating func checkStarts(time: Double) { began = time; asked = fell; fell = nil }
    /// The new tap can be the damaged one. Then the question is still open, and is asked again up to three times.
    mutating func checked(time: Double, verdict: SoundCheck.Verdict, torn: Bool = false) {
        let wasMissing = verdict == .missing; unclear = verdict == .unclear && unclear < 3 ? unclear + 1 : 0
        if unclear > 0 { fell = fell ?? asked; eager = true; lastCheck = time; return }
        lastCheck = time; tornWait = torn && !wasMissing ? min(tornWait * 3, 60) : 0.3; eager = wasMissing; silentWait = min(silentWait * 2, 60)
    }
}

/// The verdict of one check. `reference` is what the new tap has received since the check began.
struct SoundCheck {
    enum Verdict { case fine, missing, unclear }
    private typealias Sample = (time: Double, heard: Double, reference: Double, holes: UInt32, referenceHoles: UInt32)
    private var samples: [Sample] = []
    private var from: Double?
    private var suspicious = 0
    /// What the new tap and the engine received, in full-scale seconds, and for how long.
    private(set) var wanted = 0.0, got = 0.0, length = 0.0
    /// The sound arrived, but with holes that the new tap did not have.
    private(set) var torn = false
    /// The level that a repair has to bring back. Music varies, so this is less than what was heard.
    var goal: Double { wanted / max(length, 0.1) * (got == 0 || torn ? 0.5 : 0.85) }

    /// The engine gets 0.2 s more at the start and 0.1 s more at the end than the reference. That covers the different
    /// delays of the two ways, so sound that starts, stops or pulses during a check is never taken for a loss.
    mutating func add(time: Double, heard: Double, reference: Double, holes: UInt32 = 0, referenceHoles: UInt32 = 0) -> Verdict? {
        samples.append((time, heard, reference, holes, referenceHoles))
        let begin = samples[0]
        guard let from else {
            if reference > 0 { self.from = max(time + 0.05, begin.time + 0.3) } else if time - begin.time > 1.5 { return .fine }
            return nil
        }
        func last(_ t: Double) -> Sample? { samples.last { $0.time <= t + 0.02 } }
        guard let first = samples.first(where: { $0.time >= from - 0.02 }), let to = last(time - 0.1), let early = last(first.time - 0.3) else { return nil }
        length = to.time - first.time; wanted = to.reference - first.reference; got = heard - early.heard
        let loud = wanted > SoundWatch.floor * length, mine = holes &- first.holes, theirs = referenceHoles &- first.referenceHoles
        if loud, mine >= 4, theirs * 4 <= mine, let r = last(time - 0.15), holes != r.holes { torn = true; return .missing }
        guard length >= 0.3 else { return nil }
        if loud, heard - begin.heard < 1e-12 { got = 0; return .missing }
        guard length >= 1.2 else { return nil }
        if !loud { return .fine }
        // The engine cannot receive more than there is. A new tap that has holes, or far too little, is no reference.
        if got >= 1.08 * wanted { return got >= 1.5 * wanted || (theirs >= 4 && mine * 4 <= theirs) ? .unclear : .fine }
        suspicious = got < 0.9 * wanted ? suspicious + 1 : 0
        // A gap that is already over cannot be repaired any more. Only sound that is still missing counts.
        if suspicious >= 2, let r = last(time - 0.4), heard - r.heard >= 0.9 * (reference - r.reference) { suspicious = 1 }
        return suspicious >= 2 ? .missing : length >= 4 ? .fine : nil
    }
}

/// One time that sound went missing, for the latency report.
struct MissingSound: Equatable, Sendable {
    var time = Date(), route = CaptureRoute.mix, frames = 0
    var wanted = 0.0, got = 0.0, length = 0.0, torn = false
    var action = ""
    var text: String {
        let share = wanted > 0 ? got / wanted * 100 : 0
        return "\(time.formatted(date: .omitted, time: .standard)) \(route.rawValue) \(frames): received \(torn ? "every buffer with a piece missing" : "\(got == 0 ? "nothing" : "\(Int(share)) %") for \(String(format: "%.1f", length)) s"); \(action)"
    }
}

/// A new, unmuted tap on a device of its own that only measures energy.
final class LevelReference {
    private let tap: ProcessTap, device: AggregateDevice, meter: OpaquePointer, rate: Double
    private var proc: AudioDeviceIOProcID?

    init(_ target: ProcessTap.Target) throws {
        tap = try ProcessTap(target, mute: .unmuted, name: "SawTone guard")
        device = try AggregateDevice(output: nil, taps: [tap], driftCompensation: false)
        device.setBufferFrames(512); rate = max(device.sampleRate, 8000)
        meter = st_meter_create(Int32(device.hardwareInputStreams))
        var status = AudioDeviceCreateIOProcID(device.id, st_meter_proc, UnsafeMutableRawPointer(meter), &proc)
        if status == noErr { status = AudioDeviceStart(device.id, proc) }
        guard status == noErr else { throw SawToneError("The sound guard could not listen", status) }
    }
    deinit {
        if let proc { AudioDeviceStop(device.id, proc); AudioDeviceDestroyIOProcID(device.id, proc) }
        st_meter_destroy(meter)
    }
    var energy: Double { st_meter_energy(meter) / rate }
    var holes: UInt32 { st_meter_holes(meter) }
}
