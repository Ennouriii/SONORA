//  SystemAudioEngine.swift — owns taps, routing device and I/O; recovers from everything it can.
//
//  Safety model
//  ------------
//  1. Listening first. Until real samples arrive, taps are created *unmuted* and SawTone outputs silence,
//     so macOS keeps playing normally. If the capture permission is missing, taps deliver zeros forever
//     and the user simply keeps hearing unprocessed audio.
//  2. Once a non-silent sample has been captured, the taps switch to "muted when tapped" and the output
//     gate opens. From then on SawTone is the only path to the speakers.
//  3. Stopping, failing, crashing or being killed destroys the taps, which un-mutes the original audio.
import AppKit
import CoreAudio
import Foundation

final class SystemAudioEngine: @unchecked Sendable {
    enum State: Equatable {
        case off, starting, listening, active, recovering(String), failed(String)
        var isRunning: Bool { self == .listening || self == .active }
    }
    struct Info: Equatable {
        var state = State.off
        var device: OutputDevice?
        var sampleRate = 48000.0
        var bufferFrames = 0
        var latencyMs = 0.0                     // until the sound leaves the device, as far as the device reports its own part
        var addedMs = 0.0                       // the part SawTone is responsible for
        var route = CaptureRoute.mix            // the one in use; .mix when the wanted one is not possible here
        var routeProblem: String?
        var relief = 1                          // how much larger than tuned the buffer had to become
        var builds = 0                          // counts successful starts
        var permissionSuspect = false
        var restarts = 0
        var losses = 0                          // how often an app went missing and had to be fetched back
        var checks = 0                          // how often the guard listened for missing sound
        var ownTaps = 0
        var slowStart = false                   // set by the UI when starting takes unusually long
        var idle = false                        // paused because nothing is playing; the next sound resumes it
        /// What the interface shows: a paused engine is simply ready.
        var shown: State { idle && state == .active ? .listening : state }
    }
    struct Options: Equatable {
        var outputUID: String?
        var bufferFrames = 512
        var route = CaptureRoute.mix
        /// Results of the latency test by device UID. They replace the two values above on those devices.
        var tuned: [String: LatencySetup] = [:]
        func setup(for uid: String) -> LatencySetup { tuned[uid] ?? .init(route: route, frames: bufferFrames) }
    }

    let kernel: OpaquePointer
    private let io: OpaquePointer
    private let queue = DispatchQueue(label: "sawtone.engine", qos: .userInitiated)
    private let hardware: PropertyListeners
    private let deviceEvents: PropertyListeners

    // Everything below is confined to `queue`.
    private var wanted = false
    private var options = Options()
    private var plan = TapPlan()
    private var info = Info() { didSet { snapshotLock.lock(); snapshot = info; snapshotLock.unlock() } }
    private var globalTap: ProcessTap?
    private var appTaps: [ProcessTap] = []
    private var device: AggregateDevice?
    private var procID: AudioDeviceIOProcID?
    private var watch = SoundWatch()
    private var check: (reference: LevelReference, verdict: SoundCheck)?
    /// Routes on which the guard has seen a perfect match, and how much the two still differed then.
    private var exact: [String: Double] = [:]
    private var strikes = 0
    private var guardTimer: DispatchSourceTimer?
    private var guardPausedUntil = Date.distantPast
    private var losses: [Date] = []
    private var missing: [MissingSound] = []
    private var player: (device: AudioObject, proc: AudioDeviceIOProcID)?       // split route only
    private var ownBuffer: (device: AudioObject, original: UInt32)?
    /// Routes that have delivered sound. Any other one starts by listening, so it cannot silence the Mac.
    private var verified: Set<String> = []
    private var rejected: [String: String] = [:]
    private var shownSpan: Float = 0
    private var faults: [(at: Date, total: UInt32)] = []
    private var failures = 0
    private var generation = 0
    private var restartWork: DispatchWorkItem?
    private var watchdog: DispatchSourceTimer?
    private var lastCallbacks: UInt64 = 0
    private var stalledTicks = 0
    private var playbackAsked = Date.distantPast
    private var playbackHeardOf: Date?
    private var triedNewTaps = false
    private var quietSince = Date()
    private var lastHeard: UInt64 = 0
    private let playbackEvents: PropertyListeners

    // Readable from any thread, also while the queue waits for Core Audio.
    private let snapshotLock = NSLock()
    private var snapshot = Info()

    /// Seconds without sound until I/O pauses. A running audio callback keeps the Mac from going to sleep.
    /// Resuming takes up to half a second, during which macOS plays the original, so this should be rare.
    var idleAfter = 300.0
    private var workspaceTokens: [NSObjectProtocol] = []

    /// Called on the engine queue whenever `Info` changes.
    var onChange: (@Sendable (Info) -> Void)?
    /// Called on the engine queue, with I/O stopped, before running at a new format.
    var onPrepare: ((Double) -> Void)?

    init() {
        kernel = st_kernel_create()
        io = st_io_create(kernel)
        hardware = PropertyListeners(queue: queue)
        deviceEvents = PropertyListeners(queue: queue)
        playbackEvents = PropertyListeners(queue: queue)
        hardware.add(.system, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in self?.defaultOutputChanged() }
        hardware.add(.system, kAudioHardwarePropertyDevices) { [weak self] in self?.deviceListChanged() }
        hardware.add(.system, kAudioHardwarePropertyServiceRestarted) { [weak self] in self?.scheduleRestart("The macOS audio service restarted", after: 1) }
        let nc = NSWorkspace.shared.notificationCenter
        workspaceTokens = [
            nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in self?.queue.async { self?.sleep() } },
            nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in self?.queue.async { self?.scheduleRestart("Waking up", after: 1) } }
        ]
    }
    deinit {
        workspaceTokens.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        teardown(); st_io_destroy(io); st_kernel_destroy(kernel)
    }

    // MARK: Control (any thread)

    func start(_ options: Options, plan: TapPlan) {
        queue.async { [self] in self.options = options; self.plan = plan; info.relief = 1; rejected = [:]; losses = []; wanted = true; failures = 0; triedNewTaps = false; bringUp() }
    }
    func stop() { queue.async { [self] in wanted = false; restartWork?.cancel(); fadeOut(); teardown(); set(.off) } }
    /// Stop for app termination and emergency bypass: when this returns true, macOS plays natively again.
    ///
    /// Core Audio calls can block for as long as the user leaves the capture permission dialog open, so the wait is
    /// bounded. A blocked start is harmless: taps mute nothing until I/O runs, and the queued stop follows it directly.
    @discardableResult func stopNow(timeout: Double = 1.5) -> Bool {
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in wanted = false; restartWork?.cancel(); teardown(); set(.off); done.signal() }
        return done.wait(timeout: .now() + timeout) == .success
    }
    /// Rebuilds the taps, for example after the user changed the capture permission.
    func retry() { queue.async { [self] in scheduleRestart("Checking access again", after: 0) } }

    func update(options new: Options) { queue.async { [self] in guard new != options else { return }; options = new; info.relief = 1; rejected = [:]; losses = []; if wanted { scheduleRestart("Applying audio settings", after: 0) } } }
    func update(plan new: TapPlan) { queue.async { [self] in apply(new) } }
    func perform(_ work: @escaping (OpaquePointer) -> Void) { queue.async { [self] in work(kernel); if procID == nil || info.idle { st_kernel_snap(kernel) }; publishLatency() } }
    func currentInfo() -> Info { snapshotLock.lock(); defer { snapshotLock.unlock() }; return snapshot }
    func stats() -> STIOStats { var s = STIOStats(); st_io_read_stats(io, &s); return s }

    // MARK: Bring-up

    private func bringUp() {
        restartWork?.cancel()
        teardown()
        guard wanted else { set(.off); return }
        if !info.state.isRunning, case .recovering = info.state {} else { set(.starting) }
        do {
            try build()
            failures = 0
            startWatchdog(); startGuard()
        } catch {
            teardown()
            failures += 1
            let reason = error.localizedDescription
            Log.engine.error("start failed (\(self.failures)): \(reason, privacy: .public)")
            if failures < 6 { scheduleRestart(reason, after: min(0.25 * pow(2, Double(failures)), 4)) }
            else { set(.failed(reason + " Audio is playing without processing.")) }
        }
    }

    private func build() throws {
        guard let output = options.outputUID.flatMap(OutputDevice.find) ?? OutputDevice.systemDefault() else { throw SawToneError("No output device is available.") }
        guard let own = AudioProcess.object(for: getpid()) else { throw SawToneError("SawTone is not registered with Core Audio yet.") }

        let hardware = AudioObject(id: output.id), route = usableRoute(output), setup = options.setup(for: output.uid)
        // A size that suited another route is not taken over to the standard one.
        let frames = route == setup.route ? max(min(setup.frames * info.relief, 1024), setup.frames) : max(setup.frames, 512), trusted = verified.contains(key(route, output))
        let mute: CATapMuteBehavior = trusted ? .mutedWhenTapped : .unmuted, tapped = route == .mix ? nil : output.uid
        do {
            let global = try ProcessTap(plan.globalTarget(own: own), mute: mute, name: "SawTone", deviceUID: tapped)
            let perApp = try plan.apps.map { try ProcessTap(.only($0.processes), mute: mute, name: "SawTone – \($0.key)", deviceUID: tapped) }
            let aggregate = try AggregateDevice(output: route == .split ? nil : output, taps: [global] + perApp, driftCompensation: route == .mix)
            setHardwareBuffer(hardware, route == .mix ? nil : frames)
            aggregate.setBufferFrames(frames)
            let rate = aggregate.sampleRate
            guard rate >= 8000 else { throw SawToneError("The output device reports no valid sample rate.") }
            if route == .split, abs(rate - output.sampleRate) > 1 { throw SawToneError("The capture runs at \(rate) Hz and the output device at \(output.sampleRate) Hz.") }

            st_kernel_set_gate(kernel, false)
            st_kernel_prepare(kernel, rate, 4096)
            onPrepare?(rate)
            st_io_configure(io, aggregate.layout(sources: [0] + plan.apps.map(\.source), preferred: hardware.preferredStereo, playing: route == .split ? hardware : nil), rate)

            globalTap = global; appTaps = perApp; device = aggregate
            if route != .split {
                let proc = try register(aggregate.object, st_io_proc)
                procID = proc; aggregate.disableHardwareInputs(for: proc)
            } else {
                procID = try register(aggregate.object, st_io_capture_proc)
                let proc = try register(hardware, st_io_play_proc), inputs = hardware.streamChannels(kAudioObjectPropertyScopeInput).count
                hardware.disableInputs(inputs, of: inputs, for: proc)
                player = (hardware, proc)
            }
            info.route = route
            let status = startIO()
            guard status == noErr else { throw SawToneError("The audio device could not be started", status) }
            info.sampleRate = rate
        } catch {
            // Only a detour failed: the standard route is still there.
            if route != .mix { reject(route, output, error.localizedDescription) }
            throw error
        }

        generation += 1
        info.device = output; info.bufferFrames = route == .split ? Int(hardware.get(kAudioDevicePropertyBufferFrameSize, default: UInt32(0)) ?? 0) : device?.bufferFrames ?? 0
        info.ownTaps = appTaps.count; info.permissionSuspect = false; info.builds += 1
        observe(output)
        publishLatency()
        if trusted { st_kernel_set_gate(kernel, true); set(.active) } else { listen() }
        Log.engine.info("running on \(output.name, privacy: .public) at \(self.info.sampleRate) Hz, \(self.info.bufferFrames) frames, route \(route.rawValue, privacy: .public), \(self.appTaps.count) app taps")
    }

    private func register(_ on: AudioObject, _ callback: AudioDeviceIOProc) throws -> AudioDeviceIOProcID {
        var proc: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcID(on.id, callback, UnsafeMutableRawPointer(io), &proc)
        guard status == noErr, let proc else { throw SawToneError("The audio callback could not be registered", status) }
        return proc
    }
    /// Playback first, so that captured sound always has somewhere to go.
    private func startIO() -> OSStatus {
        if let player { let status = AudioDeviceStart(player.device.id, player.proc); guard status == noErr else { return status } }
        guard let device, let procID else { return kAudioHardwareNotRunningError }
        return AudioDeviceStart(device.id, procID)
    }
    private func stopIO() {
        if let device, let procID { AudioDeviceStop(device.id, procID) }
        if let player { AudioDeviceStop(player.device.id, player.proc) }
    }

    // MARK: Routes

    private func key(_ route: CaptureRoute, _ d: OutputDevice) -> String { route == .mix ? "mix" : route.rawValue + "|" + d.uid }
    /// The short routes tap the output device itself, so other apps must be playing on that device, in its first two channels.
    private func usableRoute(_ d: OutputDevice) -> CaptureRoute {
        let route = options.setup(for: d.uid).route
        guard route != .mix else { info.routeProblem = nil; return .mix }
        let why = rejected[key(route, d)] ?? Self.streamProblem(d)
        info.routeProblem = why
        return why == nil ? route : .mix
    }
    /// Why the sound of other apps cannot be taken from this device's own stream, or nil if it can.
    static func streamProblem(_ d: OutputDevice) -> String? {
        let o = AudioObject(id: d.id)
        return if d.isAggregate { "The output is an aggregate device." }
            else if d.uid != OutputDevice.systemDefault()?.uid { "The output is not the macOS default output." }
            else if o.preferredStereo != (0, 1) || (o.streamChannels(kAudioObjectPropertyScopeOutput).first ?? 0) < 1 { "Left and right are not the device’s first two channels." }
            else { nil }
    }
    private func reject(_ route: CaptureRoute, _ d: OutputDevice, _ why: String) {
        Log.engine.error("route \(route.rawValue, privacy: .public) is not usable on \(d.name, privacy: .public): \(why, privacy: .public)")
        rejected[key(route, d)] = why
    }
    /// The buffer size of the output device itself, for SawTone only. nil gives back the original.
    private func setHardwareBuffer(_ d: AudioObject, _ frames: Int?) {
        if let own = ownBuffer, frames == nil || own.device != d { own.device.set(kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal, own.original); ownBuffer = nil }
        guard let frames else { return }
        if ownBuffer == nil, let now = d.get(kAudioDevicePropertyBufferFrameSize, default: UInt32(0)) { ownBuffer = (d, now) }
        d.setBufferFrames(frames)
    }

    /// Waits for the first real sample before taking over playback. See the safety model above.
    private func listen() {
        set(.listening)
        playbackAsked = .distantPast; playbackHeardOf = nil
        let baseline = st_kernel_non_silent_frames(kernel)
        poll(generation, baseline)
    }
    private func poll(_ gen: Int, _ baseline: UInt64) {
        guard gen == generation, procID != nil, info.state == .listening else { return }
        if st_kernel_non_silent_frames(kernel) > baseline { takeOver(); return }
        // Asking every process takes a while, so once a second is enough.
        if Date().timeIntervalSince(playbackAsked) >= 1 {
            playbackAsked = Date()
            if !Self.anotherAppIsPlaying() { playbackHeardOf = nil } else if playbackHeardOf == nil { playbackHeardOf = Date() }
            if let since = playbackHeardOf, Date().timeIntervalSince(since) > 3 {
                if info.route != .mix, let d = info.device, options.tuned[d.uid] == nil { reject(info.route, d, "No sound arrived this way."); bringUp(); return }
                // macOS 26 sometimes makes a tap that stays silent. Only if a second one hears nothing either, the permission is missing.
                if !triedNewTaps { triedNewTaps = true; bringUp(); return }
                if !info.permissionSuspect { info.permissionSuspect = true; publish() }
            }
        }
        queue.asyncAfter(deadline: .now() + 0.03) { [weak self] in self?.poll(gen, baseline) }
    }
    private func takeOver() {
        if let d = info.device { verified.insert(key(info.route, d)) }
        verified.insert("mix")                  // the permission is there, which is all the standard route needs
        info.permissionSuspect = false; triedNewTaps = false
        let taps = [globalTap].compactMap { $0 } + appTaps
        if taps.allSatisfy({ $0.update(mute: .mutedWhenTapped) }) {
            st_kernel_set_gate(kernel, true)
            set(.active)
        } else { bringUp() }                    // rebuild with muting from the start
    }

    private func apply(_ new: TapPlan) {
        let old = plan
        guard new != old else { return }
        plan = new
        guard wanted, procID != nil else { return }
        if new.sameShape(as: old), (new.only == nil) == (old.only == nil), let own = AudioProcess.object(for: getpid()), let globalTap,
           globalTap.update(target: new.globalTarget(own: own)),
           zip(appTaps, new.apps).allSatisfy({ $0.update(target: .only($1.processes)) }) { return }
        scheduleRestart("Updating the mixer", after: 0.05, quiet: true)
    }

    // MARK: Teardown

    private func fadeOut() {
        guard procID != nil, info.state == .active, !info.idle else { return }
        st_kernel_set_gate(kernel, false)
        let deadline = Date().addingTimeInterval(0.12)
        usleep(5000)
        while !st_kernel_gate_settled(kernel), Date() < deadline { usleep(2000) }
    }
    private func teardown() {
        generation += 1
        watchdog?.cancel(); watchdog = nil; guardTimer?.cancel(); guardTimer = nil; check = nil
        deviceEvents.removeAll(); playbackEvents.removeAll(); info.idle = false
        stopIO()
        if let device, let procID { AudioDeviceDestroyIOProcID(device.id, procID) }
        if let player { AudioDeviceDestroyIOProcID(player.device.id, player.proc) }
        procID = nil; player = nil
        device = nil                            // aggregate first, then the taps it references
        if let own = ownBuffer { setHardwareBuffer(own.device, nil) }
        appTaps = []; globalTap = nil
        st_kernel_collect(kernel)
    }

    // MARK: Recovery

    private func scheduleRestart(_ reason: String, after delay: Double, quiet: Bool = false) {
        guard wanted else { return }
        restartWork?.cancel()
        if !quiet { set(.recovering(reason)) }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if !quiet { self.info.restarts += 1 }
            self.fadeOut(); self.bringUp()
        }
        restartWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func observe(_ output: OutputDevice) {
        let real = AudioObject(id: output.id)
        deviceEvents.add(real, kAudioDevicePropertyDeviceIsAlive) { [weak self] in
            guard let self, (real.get(kAudioDevicePropertyDeviceIsAlive, default: UInt32(0)) ?? 0) == 0 else { return }
            self.scheduleRestart("\(output.name) was disconnected", after: 0.3)
        }
        deviceEvents.add(real, kAudioDevicePropertyNominalSampleRate) { [weak self] in
            guard let self, let r = real.get(kAudioDevicePropertyNominalSampleRate, default: Float64(0)), abs(r - self.info.sampleRate) > 1 else { return }
            self.scheduleRestart("The sample rate changed", after: 0.2)
        }
        deviceEvents.add(real, kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput) { [weak self] in
            guard let self, let d = OutputDevice(output.id) else { return }
            self.info.device = d; self.publish()    // same device, different jack: only the profile changes
        }
        guard let device, player == nil else { return }
        deviceEvents.add(device.object, kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput) { [weak self] in
            guard let self, let d = self.device, d.object.streamChannels(kAudioObjectPropertyScopeOutput).isEmpty else { return }
            self.scheduleRestart("The output changed", after: 0.3)
        }
    }

    private func defaultOutputChanged() {
        if wanted, options.outputUID != nil, let d = info.device, options.setup(for: d.uid).route != .mix, usableRoute(d) != info.route { scheduleRestart("The macOS output changed", after: 0.15); return }
        guard wanted, options.outputUID == nil || OutputDevice.find(uid: options.outputUID!) == nil else { return }
        guard let now = OutputDevice.systemDefault(), now.uid != info.device?.uid || !info.state.isRunning else { return }
        scheduleRestart("Switching to \(now.name)", after: 0.15)
    }
    private func deviceListChanged() {
        guard wanted else { return }
        if case .failed = info.state { failures = 0; scheduleRestart("A device was connected", after: 0.5); return }
        // A pinned output device came back.
        if let pinned = options.outputUID, info.device?.uid != pinned, OutputDevice.find(uid: pinned) != nil { scheduleRestart("Returning to the selected output", after: 0.3) }
    }
    private func sleep() { guard wanted else { return }; restartWork?.cancel(); teardown(); set(.recovering("Sleeping")) }

    /// If callbacks stop arriving while the taps mute the originals, the user would hear nothing: rebuild.
    private func startWatchdog() {
        lastCallbacks = st_io_callback_count(io); stalledTicks = 0; quietSince = Date(); faults = []
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 0.5)
        t.setEventHandler { [weak self] in
            guard let self, self.procID != nil else { return }
            st_kernel_collect(self.kernel)
            if self.info.idle { self.resumeIfPlaying(); return }
            self.pauseIfQuiet()
            guard !self.info.idle else { return }
            let now = st_io_callback_count(self.io)
            self.stalledTicks = now == self.lastCallbacks ? self.stalledTicks + 1 : 0
            self.lastCallbacks = now
            if abs(st_io_span(self.io) - self.shownSpan) > Float(self.info.sampleRate / 1000) { self.publishLatency() }
            self.easeIfUnstable()
            // Captured on its own, sound arrives only while an app plays.
            if self.stalledTicks >= 3, self.info.route == .split, !Self.anotherAppIsPlaying() { self.stalledTicks = 0 }
            if self.stalledTicks >= 3 { self.stalledTicks = 0; self.scheduleRestart("Audio stopped flowing", after: 0) }
        }
        t.resume(); watchdog = t
    }

    /// A buffer that ran well during the latency test can still be too small later, for example under heavy load.
    private func easeIfUnstable() {
        let now = Date(), total = st_io_faults(io)
        faults.append((now, total)); faults.removeAll { now.timeIntervalSince($0.at) > 60 }
        guard let d = info.device, options.tuned[d.uid] != nil, info.bufferFrames < 1024, let first = faults.first, let recent = faults.first(where: { now.timeIntervalSince($0.at) <= 10 }) else { return }
        // Many at once, or a few that keep coming back.
        guard total &- recent.total >= 6 || total &- first.total >= 8 else { return }
        faults = []; info.relief *= 2
        Log.engine.error("\(total &- first.total) dropouts within a minute at \(self.info.bufferFrames) frames; using a larger buffer")
        scheduleRestart("Using a larger buffer", after: 0, quiet: true)
    }

    // MARK: Sound that goes missing (see SoundGuard.swift)

    private func startGuard() {
        watch.reset(); check = nil
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(20))
        t.setEventHandler { [weak self] in self?.checkForMissingSound() }
        t.resume(); guardTimer = t
    }
    /// Only while SawTone really plays, so that nothing here can ask for a permission.
    private func checkForMissingSound() {
        guard procID != nil, info.state == .active, !info.idle, Date() > guardPausedUntil else { check = nil; watch.reset(); return }
        guard let d = info.device else { return }
        let time = ProcessInfo.processInfo.systemUptime, heard = st_io_energy(io) / info.sampleRate, holes = st_io_holes(io), faults = st_io_faults(io), here = key(info.route, d) + "|" + d.uid
        if var now = check {
            _ = watch.add(time: time, heard: heard, holes: holes, faults: faults, checking: true)
            let match = compare(now.reference, tolerance: max(0.02, 100 * (exact[here] ?? 0)))
            let verdict = now.verdict.add(time: time, heard: heard, reference: now.reference.energy, holes: holes, referenceHoles: now.reference.holes, match: match); check = now
            guard let verdict else { return }
            if let match, match.isSame, match.rest < 0.003 { exact[here] = max(exact[here] ?? 0, match.rest) }
            let found = match.map { String(format: "%.4f alike, difference %.1e, damaged %.2f, level %.2f", $0.match, $0.rest, $0.damaged, $0.got / $0.wanted) } ?? "only the energy was compared"
            Log.engine.info("guard: \(String(describing: verdict), privacy: .public); \(found, privacy: .public)")
            check = nil; watch.checked(time: time, verdict: verdict)
            if verdict == .missing { fetchBack(now.verdict) }
            return
        }
        guard let reason = watch.add(time: time, heard: heard, holes: holes, faults: faults) else { return }
        watch.checkStarts(time: time)
        guard reason != .silence || Self.anotherAppIsPlaying(), let own = AudioProcess.object(for: getpid()), let new = try? LevelReference(plan.guardTarget(own: own)) else { watch.checked(time: time, verdict: .fine); return }
        check = (new, SoundCheck(comparable: exact[here] != nil, secondOpinion: watch.unclear > 0)); info.checks += 1
    }
    private func compare(_ reference: LevelReference, tolerance: Double) -> SoundMatch? {
        guard tolerance < 0.31, abs(reference.rate - info.sampleRate) < 1, let theirs = reference.latest(SoundMatch.referencePart) else { return nil }
        var mine = [Float](repeating: 0, count: SoundMatch.enginePart)
        return st_io_copy_received(io, &mine, Int32(mine.count)) ? SoundMatch.compare(engine: mine, reference: theirs, tolerance: tolerance) : nil
    }
    /// First the gentle way. If that did not bring the sound back, new taps, then the safest route. If nothing helps, the
    /// guard itself is probably wrong.
    private func fetchBack(_ found: SoundCheck) {
        guard let d = info.device else { return }
        // Such an app is in the reference but never in the output device's stream.
        if info.route != .mix, anAppPlaysElsewhere(than: d) { guardPausedUntil = Date().addingTimeInterval(5); return }
        let now = Date()
        let again = !watch.repairWorked && (losses.last.map { now.timeIntervalSince($0) < 20 } ?? false)
        strikes = again ? strikes + 1 : 1; watch.repairStarts(level: found.goal)
        losses.removeAll { now.timeIntervalSince($0) > 600 }; losses.append(now); info.losses += 1
        func note(_ action: String) {
            missing.append(MissingSound(route: info.route, frames: info.bufferFrames, wanted: found.wanted, got: found.got, length: found.length, damaged: found.damaged, action: action))
            if missing.count > 40 { missing.removeFirst() }
        }
        let canBeSafer = info.route != .mix || info.bufferFrames < 512, often = losses.count > 5 && canBeSafer
        Log.engine.error("sound went missing on route \(self.info.route.rawValue, privacy: .public), \(self.info.bufferFrames) frames, attempt \(self.strikes)")
        let taps = [globalTap].compactMap { $0 } + appTaps
        if strikes == 1, !often, taps.allSatisfy({ $0.reconnect() }) { note("reconnected"); publish(); return }
        // Nothing is missing, and two repairs changed nothing: then the comparison is wrong here, not the sound.
        if found.damaged, found.got > 0.9 * found.wanted, strikes > 2 { exact[key(info.route, d) + "|" + d.uid] = 1; strikes = 0; note("left as it is"); publish(); return }
        if strikes > (canBeSafer ? 3 : 2) { guardPausedUntil = now.addingTimeInterval(300); strikes = 0; losses = []; note("nothing helped, resting for 5 minutes"); publish(); return }
        if often || strikes == 3 {
            losses = [now]
            if info.route == .mix { info.relief *= 2 } else { reject(info.route, d, "The sound of an app went missing on it.") }
        }
        note(often || strikes == 3 ? "changed to a safer setup" : "made new taps")
        scheduleRestart("Fetching missing sound", after: 0, quiet: true)
    }
    private func anAppPlaysElsewhere(than d: OutputDevice) -> Bool {
        AudioProcess.all().contains { p in
            guard p.isPlaying, p.pid != getpid(), !plan.excluded.contains(p.object), plan.only?.contains(p.object) ?? true else { return false }
            let devices = AudioObject(id: p.object).getArray(kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput, of: AudioObjectID(0))
            return !devices.isEmpty && !devices.contains(d.id)
        }
    }
    /// The latest times that sound went missing.
    func missingSound() -> [MissingSound] { queue.sync { missing } }
    /// Everything received so far. For the latency test.
    func receivedEnergy() -> Double { st_io_energy(io) }

    // MARK: Pausing while nothing plays

    private static func anotherAppIsPlaying() -> Bool { AudioProcess.all().contains { $0.isPlaying && $0.pid != getpid() } }

    private func pauseIfQuiet() {
        let heard = st_kernel_non_silent_frames(kernel)
        if heard != lastHeard { lastHeard = heard; quietSince = Date(); return }
        guard Date().timeIntervalSince(quietSince) > idleAfter else { return }
        guard !Self.anotherAppIsPlaying() else { quietSince = Date(); return }
        stopIO()                                    // the taps stay; without I/O they mute nothing
        info.idle = true; publish()
        watchForPlayback()
    }
    /// Property notifications resume faster than the half-second timer, which remains as a safety net.
    private func watchForPlayback() {
        playbackEvents.removeAll()
        playbackEvents.add(.system, kAudioHardwarePropertyProcessObjectList) { [weak self] in
            guard let self, self.info.idle else { return }
            self.resumeIfPlaying(); if self.info.idle { self.watchForPlayback() }
        }
        for p in AudioProcess.all() where p.pid != getpid() {
            playbackEvents.add(AudioObject(id: p.object), kAudioProcessPropertyIsRunningOutput) { [weak self] in self?.resumeIfPlaying() }
        }
    }
    private func resumeIfPlaying() {
        guard info.idle, procID != nil, Self.anotherAppIsPlaying() else { return }
        playbackEvents.removeAll()
        lastCallbacks = st_io_callback_count(io); stalledTicks = 0; quietSince = Date()
        st_io_clock_restarts(io)
        let began = Date(), status = startIO()
        guard status == noErr else { scheduleRestart("Resuming", after: 0); return }
        info.idle = false; publish()
        Log.engine.info("resumed; starting the device took \(Int(Date().timeIntervalSince(began) * 1000)) ms")
    }

    /// Test hook: simulates a dead I/O thread. The watchdog must notice and rebuild.
    func simulateStall() { queue.async { [self] in stopIO() } }

    // MARK: Status

    /// The delay macOS schedules between capture and playback is known exactly once audio runs. Until then it is
    /// estimated from the buffer sizes and safety margins.
    private func publishLatency() {
        guard let d = info.device, let device, info.sampleRate > 0 else { return }
        shownSpan = st_io_span(io)
        let estimate = player.map { 2 * info.bufferFrames + device.object.safetyFrames(kAudioObjectPropertyScopeInput) + $0.device.safetyFrames(kAudioObjectPropertyScopeOutput) } ?? device.roundTripFrames
        let frames = (shownSpan > 0 ? Double(shownSpan) : Double(estimate)) + Double(st_kernel_latency_frames(kernel))
        let tuned = options.tuned[d.uid].map { $0.route == info.route ? $0.unreportedMs : 0 } ?? 0
        info.addedMs = max(frames / info.sampleRate * 1000 + tuned, 0)
        info.latencyMs = info.addedMs + Double(d.latencyFrames) / info.sampleRate * 1000
        publish()
    }
    /// What macOS reports about the devices in use, in frames. For the latency report.
    func describeHardware(_ done: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            func line(_ name: String, _ o: AudioObject) -> String {
                func v(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> Int { Int(o.get(s, scope, default: UInt32(0)) ?? 0) }
                func streams(_ scope: AudioObjectPropertyScope) -> String { o.getArray(kAudioDevicePropertyStreams, scope, of: AudioObjectID(0)).map { "\(AudioObject(id: $0).get(kAudioStreamPropertyLatency, default: UInt32(0)) ?? 0)" }.joined(separator: "+") }
                let i = kAudioObjectPropertyScopeInput, x = kAudioObjectPropertyScopeOutput, range = o.get(kAudioDevicePropertyBufferFrameSizeRange, default: AudioValueRange()) ?? .init()
                return "\(name): buffer \(v(kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal)) (\(Int(range.mMinimum))-\(Int(range.mMaximum))), safety in \(v(kAudioDevicePropertySafetyOffset, i)) out \(v(kAudioDevicePropertySafetyOffset, x)), device latency in \(v(kAudioDevicePropertyLatency, i)) out \(v(kAudioDevicePropertyLatency, x)), stream latency in [\(streams(i))] out [\(streams(x))]"
            }
            done([device.map { line("engine", $0.object) }, info.device.map { line("output", AudioObject(id: $0.id)) }].compactMap { $0 }.joined(separator: "; "))
        }
    }
    private func set(_ s: State) { guard info.state != s else { return }; info.state = s; if !s.isRunning { info.permissionSuspect = false }; publish() }
    private func publish() { onChange?(info) }
}
