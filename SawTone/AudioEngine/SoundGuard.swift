//  SoundGuard.swift — notices when macOS stops delivering an app that is still playing, or delivers it damaged.
//
//  On macOS 26 an app that stutters for a moment can lose its connection to every tap that exists at that time, and
//  taps can also fall silent without a visible reason (developer.apple.com/forums/thread/825780). Callbacks, timestamps
//  and clocks go on as usual, and because the original is muted, nobody would hear that app any more.
//
//  After a moment in which the whole Mac was overloaded, a tap can also deliver every buffer of an app with a piece
//  missing, and go on like that. This crackles, and it can cost very little energy.
//
//  A tap made afterwards is fine. So when something looks odd, and now and then as a routine, the guard opens a new,
//  unmuted tap for a moment and compares what arrives there and at the engine. That is inaudible, and nothing is kept
//  or played.
import Accelerate
import CoreAudio
import Foundation

/// How well two recordings of the same sound agree. They come from two devices, so one is a little later than the other.
struct SoundMatch: Equatable {
    /// Compared are `window` frames, with the later one at most `reach` frames behind.
    static let window = 6144, reach = 12000, enginePart = window + 2 * reach, referencePart = window + reach
    var match = 0.0                                 // 1: the same shape
    var rest = 0.0                                  // energy of the difference, as a share of the whole
    var damaged = 0.0                               // share of the pieces that differ clearly
    var got = 0.0, wanted = 0.0                     // mean power in the engine and in the new tap

    /// Nil when there is hardly any sound. `tolerance`: what counts as a clear difference, in relation to the usual power.
    static func compare(engine: [Float], reference: [Float], tolerance: Double = 0.02) -> SoundMatch? {
        guard engine.count == enginePart, reference.count == referencePart else { return nil }
        let a = reference[0..<window], power = vDSP.sumOfSquares(a), piece = 64
        guard Double(power) > SoundWatch.floor * Double(window) else { return nil }
        let (shift, match) = DelayAnalysis.delay(of: engine[...], from: a, limit: 2 * reach), b = engine[shift..<shift + window], other = vDSP.sumOfSquares(b)
        var m = SoundMatch(match: match, rest: 1, damaged: 1, got: Double(other) / Double(window), wanted: Double(power) / Double(window))
        // Which gain fits best is decided by the whole pieces, so that a missing one does not make the others look wrong.
        let gains = stride(from: 0, to: window, by: piece).compactMap { p -> Float? in let x = a[p..<p + piece], e = vDSP.sumOfSquares(x); return e > 0.1 * power * Float(piece) / Float(window) ? vDSP.dot(x, engine[(shift + p)..<(shift + p + piece)]) / e : nil }.sorted()
        guard !gains.isEmpty, gains[gains.count / 2] > 0 else { return m }
        let gain = gains[gains.count / 2], difference = vDSP.subtract(b, vDSP.multiply(gain, a)), whole = gain * gain * power
        m.rest = Double(vDSP.sumOfSquares(difference) / whole); let limit = Float(tolerance) * whole * Float(piece) / Float(window)
        m.damaged = Double(stride(from: 0, to: window, by: piece).filter { vDSP.sumOfSquares(difference[$0..<$0 + piece]) > limit }.count) / Double(window / piece)
        return m
    }
    var isSame: Bool { match > 0.9 && damaged < 0.015 }
    var isDifferent: Bool { damaged >= 0.1 }
}

/// Decides when a check is worth it, from what the engine has received so far.
struct SoundWatch {
    enum Reason { case silence, drop, routine, torn, trouble }
    static let floor = 1e-7                         // -70 dBFS: quieter than that, nobody can tell
    private var history: [(time: Double, heard: Double, holes: UInt32)] = []
    private var lastCheck: Double?
    private var began = -Double.infinity            // when that check started
    private var fell: Double?                       // the level before a drop that nothing has explained yet
    /// A tap can be deaf from the beginning, so silence after a start is looked into soon, then less and less often.
    private var silentWait = 1.5, eager = false
    private var goal: Double?                       // the level that the last repair has to bring back
    private var repaired: (time: Double, heard: Double, holes: UInt32)?
    /// Whether a check has confirmed the last repair.
    private(set) var repairWorked = false
    private var confirm = false
    /// Sound can have holes of its own, so checks that find nothing wrong with them become rare.
    private var tornWait = 0.3
    /// A jump of the clock, or a dip that is over again. Often harmless, so these checks become rare as well.
    private var trouble: Double?, lastTrouble = -Double.infinity, troubleWait = 1.0, faults: UInt32?
    private var reason = Reason.routine
    /// What the current check was about, and how many in a row had a useless reference.
    private var asked: Double?
    private(set) var unclear = 0

    /// For a new start. A repair can be one, and still has to prove itself.
    mutating func reset() { let old = self; self = SoundWatch(); goal = old.goal; repairWorked = old.repairWorked; eager = old.eager; confirm = old.confirm }
    /// A repair that fails leaves the sound as low as it was. That is not another drop, so it has to be looked for.
    mutating func repairStarts(level: Double) { goal = level; repaired = nil; repairWorked = false; confirm = true; troubleWait = 1 }
    /// Ten times a second, also during a check: whatever goes missing then is missing in the new tap as well, so it
    /// takes another check to find it. That is why a drop is remembered until the sound is back or was checked.
    /// `heard`: energy in full-scale seconds; `holes` and `faults`: see SawToneIO.h. All of them only ever grow.
    mutating func add(time: Double, heard: Double, holes: UInt32 = 0, faults: UInt32 = 0, checking: Bool = false) -> Reason? {
        guard let r = next(time: time, heard: heard, holes: holes, faults: faults, checking: checking) else { return nil }
        reason = r; return r
    }
    private mutating func next(time: Double, heard: Double, holes: UInt32, faults: UInt32, checking: Bool) -> Reason? {
        history.append((time, heard, holes)); if history.count > 14 { history.removeFirst() }
        let since = time - (lastCheck ?? time); if lastCheck == nil { lastCheck = time }
        if faults != (self.faults ?? faults) { noteTrouble(time) }
        self.faults = faults
        if let goal {
            if let then = repaired {
                if time - then.time > 1 { if (heard - then.heard) / (time - then.time) < goal { fell = goal }; self.goal = nil }
            } else { repaired = (time, heard, holes) }
        }
        if !checking, since > tornWait, let from = history.first(where: { $0.time > time - 0.45 && $0.time >= lastCheck ?? 0 }), holes &- from.holes >= 4 { return .torn }
        guard history.count == 14 else { return nil }
        let a = history[0], b = history[10], c = history[13]
        let before = (b.heard - a.heard) / (b.time - a.time), now = (c.heard - b.heard) / (c.time - b.time)
        if let level = fell, now >= 0.9 * level { fell = nil; noteTrouble(time) }
        if fell == nil, a.time >= began, before > Self.floor, now < 0.8 * before { fell = before }
        if checking { return nil }
        if now < 1e-12 { return (fell != nil && since > 2) || since > silentWait ? .silence : nil }
        silentWait = 10
        if fell != nil, since > (eager ? 2 : 5) { return .drop }
        guard now > Self.floor else { return nil }
        if let t = trouble, time - t > 0.4, since > troubleWait { return .trouble }
        return since > (unclear > 0 ? 2 : confirm ? 1.2 : 30) ? .routine : nil
    }
    private mutating func noteTrouble(_ time: Double) { if time - lastTrouble > 60 { troubleWait = 1 }; trouble = time; lastTrouble = time }
    mutating func checkStarts(time: Double) { began = time; asked = fell; fell = nil; trouble = nil }
    /// The new tap can be the damaged one. Then the question is still open, and is asked again up to three times.
    mutating func checked(time: Double, verdict: SoundCheck.Verdict) {
        let wasMissing = verdict == .missing; lastCheck = time
        unclear = verdict == .unclear && unclear < 3 ? unclear + 1 : 0
        if unclear > 0 { fell = fell ?? asked; eager = true; return }
        if !wasMissing { repairWorked = true; confirm = false; if reason == .trouble { troubleWait = min(troubleWait * 2, 30) } }
        tornWait = reason == .torn && !wasMissing ? min(tornWait * 3, 60) : 0.3; eager = wasMissing; silentWait = min(silentWait * 2, 60)
    }
}

/// The verdict of one check. `reference` is what the new tap has received since the check began.
struct SoundCheck {
    enum Verdict { case fine, missing, unclear }
    private typealias Sample = (time: Double, heard: Double, reference: Double, holes: UInt32, referenceHoles: UInt32)
    /// Whether this route has delivered a perfect match before. Only then does a difference mean damage.
    var comparable = false
    /// The check before this one was unclear, so if this new tap disagrees with the engine too, the engine is wrong.
    var secondOpinion = false
    private var samples: [Sample] = []
    private var from: Double?, differs: Double?
    private var suspicious = 0
    /// What the new tap and the engine received, in full-scale seconds, and for how long.
    private(set) var wanted = 0.0, got = 0.0, length = 0.0
    /// The sound arrived, but not as the new tap received it.
    private(set) var damaged = false
    /// The level that a repair has to bring back. Music varies, so this is less than what was heard.
    var goal: Double { wanted / max(length, 0.1) * (got == 0 || damaged ? 0.5 : 0.85) }

    init(comparable: Bool = false, secondOpinion: Bool = false) { self.comparable = comparable; self.secondOpinion = secondOpinion }

    /// The engine gets 0.2 s more at the start and 0.1 s more at the end than the reference. That covers the different
    /// delays of the two ways, so sound that starts, stops or pulses during a check is never taken for a loss.
    mutating func add(time: Double, heard: Double, reference: Double, holes: UInt32 = 0, referenceHoles: UInt32 = 0, match: SoundMatch? = nil) -> Verdict? {
        samples.append((time, heard, reference, holes, referenceHoles))
        let begin = samples[0]
        guard let from else {
            if reference > 0 { self.from = max(time + 0.05, begin.time + 0.3) } else if time - begin.time > 1.5 { return .fine }
            return nil
        }
        if let m = match {
            if m.isSame { return .fine }
            if !m.isDifferent { differs = nil } else if comparable {
                // A single dropout has left the compared part by then.
                let since = differs ?? time; differs = since
                if time - since >= 0.35 {
                    if m.got > 1.03 * m.wanted || (m.got > 0.97 * m.wanted && !secondOpinion) { return .unclear }
                    length = 1; wanted = m.wanted; got = m.got; damaged = true; return .missing
                }
            }
        }
        func last(_ t: Double) -> Sample? { samples.last { $0.time <= t + 0.02 } }
        guard let first = samples.first(where: { $0.time >= from - 0.02 }), let to = last(time - 0.1), let early = last(first.time - 0.3) else { return nil }
        length = to.time - first.time; wanted = to.reference - first.reference; got = heard - early.heard
        let loud = wanted > SoundWatch.floor * length, mine = holes &- first.holes, theirs = referenceHoles &- first.referenceHoles
        if loud, mine >= 4, theirs * 4 <= mine, let r = last(time - 0.15), holes != r.holes { damaged = true; got = min(got, wanted); return .missing }
        guard length >= 0.3 else { return nil }
        if loud, heard - begin.heard < 1e-12 { got = 0; return .missing }
        guard length >= 1.2, differs == nil else { return nil }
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
    var wanted = 0.0, got = 0.0, length = 0.0, damaged = false
    var action = ""
    var text: String {
        let share = wanted > 0 ? got / wanted * 100 : 0
        let what = got == 0 ? "nothing" : damaged && share > 89 ? "damaged sound" : "\(Int(share)) %"
        return "\(time.formatted(date: .omitted, time: .standard)) \(route.rawValue) \(frames): received \(what)\(damaged ? "" : " for \(String(format: "%.1f", length)) s"); \(action)"
    }
}

/// A new, unmuted tap on a device of its own that only measures energy.
final class LevelReference {
    private let tap: ProcessTap, device: AggregateDevice, meter: OpaquePointer
    let rate: Double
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
    func latest(_ frames: Int) -> [Float]? { var x = [Float](repeating: 0, count: frames); return st_meter_copy_received(meter, &x, Int32(frames)) ? x : nil }
}
