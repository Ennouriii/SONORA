//  AppModel.swift — the single source of truth between the UI, the engine and disk.
import AppKit
import CoreAudio
import Observation
import UniformTypeIdentifiers

/// The five pages of the Studio window.
enum AppSection: String, CaseIterable, Identifiable {
    case sound, apps, headphones, devices, settings
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self { case .sound: "slider.vertical.3"; case .apps: "square.stack.3d.down.right"; case .headphones: "headphones"; case .devices: "hifispeaker"; case .settings: "gearshape" }
    }
}
/// What the Sound page shows.
enum SoundPage: String, CaseIterable, Identifiable {
    case equalizer, effects, spatial, levels, presets
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

@MainActor @Observable
final class AppModel {
    // MARK: Persisted state

    var sound: SoundProfile {
        didSet {
            guard sound != oldValue else { return }
            push(); save()
            if sound.convolution != oldValue.convolution { reloadImpulse() }
            if sound.headphone != oldValue.headphone, let key = currentOutput?.key { headphoneByOutput[key] = sound.headphone }
        }
    }
    var master: MasterSettings { didSet { if master != oldValue { push(); save() } } }
    var bypass: Bool { didSet { if bypass != oldValue { push(); save() } } }
    var settings: AppSettings { didSet { if settings != oldValue { settingsChanged(from: oldValue); save() } } }
    var presets: [Preset] { didSet { if presets != oldValue { push(); save(); evaluateAutomation() } } }
    var activePresetID: UUID? { didSet { if activePresetID != oldValue { save() } } }
    var deviceProfiles: [String: DeviceProfile] { didSet { if deviceProfiles != oldValue { save() } } }
    var appSettings: [String: AppMixSettings] { didSet { if appSettings != oldValue { replan(); push(); save() } } }
    var rules: [AutomationRule] { didSet { if rules != oldValue { save(); evaluateAutomation() } } }
    var headphones: [HeadphoneProfile] { didSet { if headphones != oldValue { push(); save() } } }
    /// The headphone choice belongs to the output it was made for.
    private(set) var headphoneByOutput: [String: HeadphoneSelection] { didSet { if headphoneByOutput != oldValue { save() } } }

    // MARK: Live state

    var section = AppSection.sound
    var soundPage = SoundPage.equalizer
    var selectedBand = 5
    var editingChannel = StereoChannel.left
    private(set) var engineInfo = SystemAudioEngine.Info()
    private(set) var devices: [OutputDevice] = []
    private(set) var apps: [AudioApp] = []
    private(set) var activeRule: AutomationRule?
    private(set) var loadedDeviceProfile: String?
    private(set) var previewing: Preset?
    private(set) var impulseInfo: ImpulseResponse.Info?
    private(set) var impulseError: String?
    private(set) var refusedShortcuts: [ShortcutAction] = []
    /// `quick` is the short test behind the offer in the small window; `outcome` is what it says afterwards.
    struct LatencyState: Equatable { var progress: Double?; var step = ""; var report: LatencyTest.Report?; var problem: String?; var quick = false; var outcome: String? }
    var latency = LatencyState()
    var isMeasuring: Bool { latency.progress != nil }
    var message: UserMessage?
    struct UserMessage: Identifiable, Equatable { let id = UUID(); var title: String; var body: String }

    @ObservationIgnored let engine = SystemAudioEngine()
    @ObservationIgnored let store: ConfigurationStore
    let meters: MeterModel
    let analyzer: SpectrumAnalyzer

    @ObservationIgnored private var planner = TapPlanner()
    @ObservationIgnored private var soundBeforeAutomation: (eq: EQSettings, effects: PresetEffects?, preset: UUID?)?
    @ObservationIgnored private var hotKeys: HotKeys?
    @ObservationIgnored private var listeners: PropertyListeners?
    @ObservationIgnored private var refreshTimer: Timer?
    @ObservationIgnored private var seconds = 0
    @ObservationIgnored var mixerIsVisible = false { didSet { if mixerIsVisible, !oldValue { refreshApps() } } }
    @ObservationIgnored private var latencyTest: LatencyTest?
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var listeningAttenuation = 0.0
    @ObservationIgnored private var impulseKey = ""
    @ObservationIgnored private var started = false
    @ObservationIgnored private var stateSince = Date()
    @ObservationIgnored private let hal = DispatchQueue(label: "sawtone.hal", qos: .userInitiated)
    @ObservationIgnored private var querying: Set<String> = []
    @ObservationIgnored private var queryAgain: [String: () -> Void] = [:]

    init(store: ConfigurationStore = ConfigurationStore(previous: ConfigurationStore.previousFolder)) {
        self.store = store
        let (c, outcome) = store.load()
        sound = c.sound; master = c.master; bypass = c.bypass; settings = c.settings; presets = c.presets; activePresetID = c.activePresetID
        deviceProfiles = c.deviceProfiles; appSettings = c.apps; rules = c.rules; headphones = c.headphones; headphoneByOutput = c.headphoneByOutput
        meters = MeterModel(engine: engine); analyzer = SpectrumAnalyzer(kernel: engine.kernel)
        if case .fresh = outcome { activePresetID = presets.first?.id }
        if case .recovered(let why) = outcome { message = .init(title: "Settings were restored", body: why) }
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        if let id = settings.defaultPresetID, let p = presets.first(where: { $0.id == id }) { sound.apply(p); activePresetID = id }
        engine.onChange = { [weak self] info in DispatchQueue.main.async { MainActor.assumeIsolated { self?.engineChanged(info) } } }
        analyzer.metersAreRunning = { [weak self] in self?.meters.isRunning == true }
        meters.onUpdate = { [weak self] in self?.analyzer.showWaitingFrame() }
        analyzer.configure(settings.analyzer, lowCPU: settings.lowCPU)
        let l = PropertyListeners(queue: .main)
        l.add(.system, kAudioHardwarePropertyDevices) { [weak self] in MainActor.assumeIsolated { self?.refreshDevices() } }
        l.add(.system, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in MainActor.assumeIsolated { self?.refreshDevices() } }
        l.add(.system, kAudioHardwarePropertyProcessObjectList) { [weak self] in MainActor.assumeIsolated { self?.refreshApps() } }
        listeners = l
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            tokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.evaluateAutomation() } })
        }
        tokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { if self?.engineInfo.permissionSuspect == true { self?.engine.retry() } } })
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.everySecond() } }
        refreshTimer?.tolerance = 0.2
        hotKeys = HotKeys { [weak self] in self?.perform($0) }
        refusedShortcuts = hotKeys?.register(settings.shortcuts) ?? []
        applyAppearance()
        reloadImpulse(); push(); refreshDevices()
        refreshApps { [weak self] in if let self, self.settings.engineEnabled { self.startEngine() } }
        evaluateAutomation()
    }

    /// Returns false when Core Audio did not answer in time.
    func shutdown() -> Bool {
        let stopped = engine.stopNow()
        store.saveNow(configuration)
        return stopped
    }

    /// Core Audio calls block while macOS shows its permission dialog, so none may run on the main thread.
    /// One query per name is in flight at a time; a request made meanwhile runs once afterwards.
    private func query<T>(_ name: String, _ work: @escaping () -> T, _ done: @escaping @MainActor (T) -> Void) {
        guard querying.insert(name).inserted else { queryAgain[name] = { [weak self] in MainActor.assumeIsolated { self?.query(name, work, done) } }; return }
        hal.async {
            let result = work()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.querying.remove(name); done(result); self.queryAgain.removeValue(forKey: name)?()
                }
            }
        }
    }

    var configuration: Configuration {
        Configuration(sound: sound, master: master, bypass: bypass, activePresetID: activePresetID, settings: settings, presets: presets, deviceProfiles: deviceProfiles, apps: appSettings, rules: rules, headphones: headphones, headphoneByOutput: headphoneByOutput)
    }
    private func save() { if started { store.save(configuration) } }

    // MARK: Engine

    var isOn: Bool { get { settings.engineEnabled } set { settings.engineEnabled = newValue } }
    private var engineOptions: SystemAudioEngine.Options { .init(outputUID: settings.outputUID, bufferFrames: settings.lowCPU ? max(settings.bufferFrames, 1024) : settings.bufferFrames, tuned: settings.lowCPU ? [:] : settings.latencySetups) }
    private func startEngine() { push(); engine.start(engineOptions, plan: planner.plan(apps: apps, settings: appSettings)) }

    /// Tears the audio path down immediately. macOS plays every application natively again.
    func emergencyBypass() {
        latencyTest?.cancel()
        let stopped = engine.stopNow()
        settings.engineEnabled = false
        message = stopped ? nil : .init(title: "Core Audio is not responding", body: "SawTone disconnects as soon as it answers. If you hear nothing, quit SawTone: macOS then plays every app directly.")
    }

    func engineChanged(_ info: SystemAudioEngine.Info) {
        let old = engineInfo
        engineInfo = info
        if info.state != old.state { stateSince = Date() }
        if info.device?.key != old.device?.key, let d = info.device { outputChanged(to: d) }
        if info.sampleRate != old.sampleRate { reloadImpulse() }
        if case .failed(let why) = info.state, info.state != old.state, settings.notifications { Notifier.post("SawTone stopped processing", why) }
    }

    /// Sends the complete parameter set to the audio thread.
    private func push() {
        // Neutral, but not bypassed: the limiter looks 1.5 ms ahead, and the measurement has to include that.
        if isMeasuring { var plain = KernelParameters.build(sound: .init(), master: .init(), bypass: false, headphone: nil); st_kernel_set_params(engine.kernel, &plain); return }
        let current = previewing.map { p in var s = sound; s.apply(p); return s } ?? sound
        let byID = Dictionary(presets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let sources = planner.slots.map { key, slot in let s = appSettings[key] ?? AppMixSettings(name: key); return KernelParameters.Source(index: slot, settings: s, preset: s.presetID.flatMap { byID[$0] }) }
        var p = KernelParameters.build(sound: current, master: master, bypass: bypass, headphone: selectedHeadphone, sources: sources, quality: settings.quality, lowCPU: settings.lowCPU, listeningAttenuation: listeningAttenuation)
        st_kernel_set_params(engine.kernel, &p)
    }
    private func replan() { let plan = planner.plan(apps: apps, settings: appSettings); push(); if !isMeasuring { engine.update(plan: plan) } }

    /// macOS announces new audio processes itself. Whether each one is playing matters only while the mixer shows it.
    private func everySecond() {
        seconds += 1
        if mixerIsVisible || seconds % 10 == 0 { refreshApps() }
        if engineInfo.state == .starting, !engineInfo.slowStart, Date().timeIntervalSince(stateSince) > 2 { engineInfo.slowStart = true }
        if effects.loudness.enabled || appSettings.values.contains(where: { $0.processing == .preset }) {
            let device = engineInfo.device
            query("volume", { device?.systemVolumeDb() ?? 0 }) { [weak self] volume in
                guard let self else { return }
                let a = max(0, -(volume + self.master.gain))
                if abs(a - self.listeningAttenuation) > 0.5 { self.listeningAttenuation = a; self.push() }
            }
        }
    }

    private func settingsChanged(from old: AppSettings) {
        if isMeasuring { if settings.engineEnabled != old.engineEnabled || settings.outputUID != old.outputUID { latencyTest?.cancel() } }      // the engine follows when the test ends
        else if settings.engineEnabled != old.engineEnabled { settings.engineEnabled ? startEngine() : engine.stop() }
        else if settings.latencySetups != old.latencySetups || settings.outputUID != old.outputUID || settings.bufferFrames != old.bufferFrames || settings.lowCPU != old.lowCPU { engine.update(options: engineOptions) }
        if settings.quality != old.quality || settings.lowCPU != old.lowCPU { push() }
        analyzer.configure(settings.analyzer, lowCPU: settings.lowCPU)
        meters.rate = settings.lowCPU ? 12 : 30
        if settings.shortcuts != old.shortcuts { refusedShortcuts = hotKeys?.register(settings.shortcuts) ?? [] }
        if settings.appearance != old.appearance { applyAppearance() }
        if settings.menuBarOnly != old.menuBarOnly { NSApp.setActivationPolicy(settings.menuBarOnly ? .accessory : .regular); if !settings.menuBarOnly { NSApp.activate() } }
        if settings.automationEnabled != old.automationEnabled { evaluateAutomation() }
        if settings.notifications, !old.notifications { Notifier.requestPermission { ok in if !ok { self.settings.notifications = false; self.message = .init(title: "Notifications are off", body: "Allow notifications for SawTone in System Settings → Notifications.") } } }
    }
    func applyAppearance() { NSApp.appearance = settings.appearance == .system ? nil : NSAppearance(named: settings.appearance == .dark ? .darkAqua : .aqua) }

    func perform(_ a: ShortcutAction) {
        switch a {
        case .toggleEngine: isOn.toggle()
        case .toggleEqualizer: sound.eq.enabled.toggle()
        case .toggleHeadphones: if selectedHeadphone != nil { sound.headphone.enabled.toggle() }
        case .toggleBypass: bypass.toggle()
        case .mute: master.muted.toggle()
        case .volumeUp: master.gain = min(master.gain + 2, master.maximum)
        case .volumeDown: master.gain = max(master.gain - 2, MasterSettings.floor)
        case .nextPreset: stepPreset(1)
        case .previousPreset: stepPreset(-1)
        case .emergencyBypass: emergencyBypass()
        }
    }

    /// Sets SawTone's output gain; going above 0 dB switches boost on.
    func setOutputGain(_ g: Double) {
        var m = master
        m.allowBoost = g > 0 || (m.allowBoost && g == 0)
        m.gain = min(max(g, MasterSettings.floor), m.maximum)
        if g > MasterSettings.floor { m.muted = false }
        master = m
    }

    // MARK: Devices

    func refreshDevices() {
        query("devices", { (OutputDevice.all(), OutputDevice.systemDefault()) }) { [weak self] all, current in
            if self?.devices != all { self?.devices = all }
            if self?.systemDefaultDevice != current { self?.systemDefaultDevice = current }
        }
    }
    private(set) var systemDefaultDevice: OutputDevice?

    /// The output that SawTone uses, or would use if it were on.
    var currentOutput: OutputDevice? { (isOn ? engineInfo.device : nil) ?? devices.first { $0.uid == settings.outputUID } ?? systemDefaultDevice }

    private func outputChanged(to d: OutputDevice) {
        loadedDeviceProfile = nil
        // Before anything was stored, the choice that is already there belongs to the first output.
        if headphoneByOutput.isEmpty { headphoneByOutput[d.key] = sound.headphone }
        // An output without a choice of its own gets no correction: it would be the one for some other headphones.
        sound.headphone = headphoneByOutput[d.key] ?? .init()
        if settings.autoDeviceProfiles, let p = deviceProfiles[d.key], p.autoLoad { loadDeviceProfile(d.key) }
        evaluateAutomation()
    }
    func saveDeviceProfile(for d: OutputDevice) {
        deviceProfiles[d.key] = DeviceProfile(name: d.name, transport: d.transport.rawValue, sound: sound, gain: master.gain, autoLoad: deviceProfiles[d.key]?.autoLoad ?? true)
        if d.key == engineInfo.device?.key { loadedDeviceProfile = d.key }
    }
    func loadDeviceProfile(_ key: String) {
        guard let p = deviceProfiles[key] else { return }
        soundBeforeAutomation = nil; activeRule = nil
        var s = p.sound; s.eq = s.eq.validated()
        if let choice = headphoneByOutput[key] { s.headphone = choice }         // may be newer than the profile
        sound = s; master.gain = min(p.gain, master.maximum)
        activePresetID = presets.first(where: s.matches)?.id
        loadedDeviceProfile = key
        if settings.notifications { Notifier.post(p.name, "Loaded the saved profile for this device.") }
    }

    // MARK: Applications

    func refreshApps(then: (() -> Void)? = nil) {
        query("apps", { AudioAppResolver.group(AudioProcess.all()) }) { [weak self] now in self?.appsChanged(to: now); then?() }
    }
    private func appsChanged(to now: [AudioApp]) {
        guard now != apps else { return }
        let structureChanged = now.map(\.id) != apps.map(\.id) || now.map(\.processes) != apps.map(\.processes)
        apps = now
        if structureChanged { replan() }
    }
    func mix(for app: AudioApp) -> AppMixSettings { appSettings[app.id] ?? AppMixSettings(name: app.name) }
    func setMix(_ s: AppMixSettings, for app: AudioApp) { appSettings[app.id] = s.isDefault ? nil : s }
    /// Where the meters keep the level of an app that has its own capture path.
    func meterSlot(for app: AudioApp) -> Int? { engineInfo.ownTaps > 0 ? planner.slots[app.id] : nil }

    // MARK: Equalizer

    func updateBand(_ i: Int, _ change: (inout EQBand) -> Void) { sound.eq.update(i, channel: editingChannel, change) }
    func resetBand(_ i: Int) { updateBand(i) { $0 = EQBand(frequency: EQBand.defaultFrequencies[i]) } }
    func resetEqualizer() { let on = sound.eq.enabled, linked = sound.eq.linked; sound.eq = EQSettings(); sound.eq.enabled = on; sound.eq.linked = linked }
    func restoreDefaultFrequencies() { for ch in StereoChannel.allCases { for i in 0..<EQBand.count { sound.eq.update(i, channel: ch) { $0.frequency = EQBand.defaultFrequencies[i] } } } }
    func setEQLinked(_ on: Bool) { if on { sound.eq.copy(from: editingChannel); editingChannel = .left }; sound.eq.linked = on }

    // MARK: Presets

    var activePreset: Preset? { presets.first { $0.id == activePresetID } }
    var isPresetModified: Bool {
        guard let p = activePreset else { return false }
        return !sound.matches(p)
    }
    /// The effects that are heard: the user's own and those of the preset. Setting one makes it the user's own.
    var effects: EffectsSettings { get { sound.allEffects } set { sound.edit(effects: newValue) } }
    var spatial: SpatialSettings { get { sound.allSpatial } set { sound.edit(spatial: newValue) } }
    /// Names of the effects that are on only because of the preset.
    var effectsFromPreset: [String] { sound.eq.enabled ? sound.presetEffects?.effects.activeNames.filter { !sound.effects.activeNames.contains($0) } ?? [] : [] }
    func applyPreset(_ id: UUID) {
        guard let p = presets.first(where: { $0.id == id }) else { return }
        previewing = nil
        if activeRule != nil { soundBeforeAutomation = nil; activeRule = nil }   // a manual choice ends automation until the next trigger
        sound.apply(p); activePresetID = id
    }
    private func stepPreset(_ by: Int) {
        guard !presets.isEmpty else { return }
        let i = presets.firstIndex { $0.id == activePresetID } ?? 0
        applyPreset(presets[(i + by + presets.count) % presets.count].id)
    }
    func preview(_ p: Preset?) { previewing = p; push() }
    func currentAsPreset(_ name: String) -> Preset { var eq = sound.eq; eq.enabled = true; return Preset(name: PresetLibrary.uniqueName(name, in: presets), eq: eq, effects: effects, spatial: spatial) }
    func saveAsPreset(_ name: String) { let p = currentAsPreset(name); presets.append(p); sound.presetEffects = PresetEffects(p); activePresetID = p.id }
    func overwritePreset(_ id: UUID) { guard let i = presets.firstIndex(where: { $0.id == id }) else { return }; let now = currentAsPreset(""); presets[i].eq = now.eq; presets[i].effects = now.effects; presets[i].spatial = now.spatial; sound.presetEffects = PresetEffects(presets[i]); activePresetID = id }
    func renamePreset(_ id: UUID, to name: String) { guard let i = presets.firstIndex(where: { $0.id == id }) else { return }; presets[i].name = PresetLibrary.uniqueName(name, in: presets, excluding: id) }
    func duplicatePreset(_ id: UUID) { guard let i = presets.firstIndex(where: { $0.id == id }) else { return }; var p = presets[i]; p.id = UUID(); p.factoryKey = nil; p.name = PresetLibrary.uniqueName(p.name + " copy", in: presets); presets.insert(p, at: i + 1) }
    func deletePreset(_ id: UUID) { presets.removeAll { $0.id == id && !$0.isFactory }; if activePreset == nil { activePresetID = nil } }
    func restoreFactoryPresets() { presets = PresetLibrary.restoringFactory(presets) }

    // MARK: Latency

    var latencyReportFile: URL { store.file.deletingLastPathComponent().appendingPathComponent("Latency Report.txt") }
    func measureLatency(quick: Bool = false) {
        guard !isMeasuring else { return }
        latency = .init(progress: 0, step: "Preparing", quick: quick)
        meters.statsArePaused = true; push()
        let test = quick ? LatencyTest(engine: engine, outputUID: settings.outputUID, setups: LatencyTest.quickSetups, shortRun: 2, longRun: 6) : LatencyTest(engine: engine, outputUID: settings.outputUID)
        latencyTest = test
        test.run { [weak self] e in DispatchQueue.main.async { MainActor.assumeIsolated { self?.latencyTestDid(e) } } }
    }
    func stopMeasuring() { latencyTest?.cancel() }
    private func latencyTestDid(_ e: LatencyTest.Event) {
        let quick = latency.quick
        switch e {
        case .progress(let p, let step): latency.progress = p; latency.step = step; return
        case .finished(let r):
            if !settings.latencyAsked.contains(r.deviceUID) { settings.latencyAsked.append(r.deviceUID) }
            let outcome = quick ? useQuickResult(r) : nil           // first, because the engine does not follow settings while `isMeasuring`
            latency = .init(report: r, quick: quick, outcome: outcome)
            do { try Data(r.text.utf8).write(to: latencyReportFile, options: .atomic) } catch { latency.problem = "The report could not be saved: \(error.localizedDescription)" }
        case .failed(let why): latency = .init(problem: why, quick: quick, outcome: quick ? "Nothing was changed. " + why : nil)
        }
        latencyTest = nil; meters.statsArePaused = false
        if isOn { startEngine() } else { push(); engine.stop() }
    }
    /// Uses a measured setup on the device it was measured on.
    func use(_ result: LatencyResult, on uid: String) {
        var setup = result.setup; setup.unreportedMs = result.delayMs - result.scheduledMs
        var s = settings; s.latencySetups[uid] = setup; s.lowCPU = false; settings = s
    }

    /// The output for which the small window offers the quick test: one that has not been measured and whose own delay
    /// does not make the difference pointless, as with Bluetooth and AirPlay.
    var latencyOffer: OutputDevice? {
        guard !isMeasuring, let d = engineInfo.device, engineInfo.state.isRunning, !engineInfo.permissionSuspect, !settings.lowCPU, [.builtIn, .headphones, .usb, .thunderbolt].contains(d.transport),
              settings.latencySetups[d.uid] == nil, !settings.latencyAsked.contains(d.uid) else { return nil }
        return d
    }
    var showsLatencyBar: Bool { latencyOffer != nil || latency.outcome != nil || (latency.quick && isMeasuring) }
    func declineLatencyOffer() { if let d = latencyOffer { settings.latencyAsked.append(d.uid) } }
    func closeLatencyOutcome() { latency.outcome = nil }
    private func useQuickResult(_ r: LatencyTest.Report) -> String {
        let usual = r.results.first { $0.setup.route == .mix && $0.problem == nil }?.delayMs
        if let e = r.everyday, e.delayMs < (usual ?? .infinity) - 3 {
            use(e, on: r.deviceUID)
            return String(format: "Done. SawTone now adds %.0f ms", e.delayMs) + (usual.map { String(format: " instead of %.0f ms", $0) } ?? "") + " on \(r.deviceName)."
        }
        return "The standard setup is already the best one for \(r.deviceName)."
    }
    func forgetMeasuredSetup(_ uid: String) { settings.latencySetups[uid] = nil }

    // MARK: Headphones and impulse responses

    var selectedHeadphone: HeadphoneProfile? { sound.headphone.profileID.flatMap { id in headphones.first { $0.id == id } ?? HeadphoneDatabase.bundled.profile(id) } }

    func chooseHeadphoneFiles() { let u = open([.plainText], multiple: true); if !u.isEmpty { importHeadphoneProfiles(u) } }
    func importHeadphoneProfiles(_ urls: [URL]) {
        var problems: [String] = []
        for url in urls {
            do {
                let text = try String(contentsOf: url, encoding: .utf8)
                let name = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: " ParametricEQ", with: "").replacingOccurrences(of: " FixedBandEQ", with: "")
                let p = try AutoEQParser.parse(text, name: name)
                headphones.append(p); sound.headphone = .init(enabled: true, profileID: p.id)
            } catch { problems.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        if !problems.isEmpty { message = .init(title: "Some profiles could not be imported", body: problems.joined(separator: "\n")) }
    }

    /// A blank profile of one's own, ready to name and fill with filters on the Headphones page.
    func newHeadphoneProfile() {
        var name = "New profile", suffix = 2
        while headphones.contains(where: { $0.name == name }) { name = "New profile \(suffix)"; suffix += 1 }
        let p = HeadphoneProfile(name: name, source: "Custom", preamp: 0, filters: [.init(kind: .peaking, frequency: 1000, gain: 0, q: 1)])
        headphones.append(p); sound.headphone = .init(enabled: true, profileID: p.id)
    }

    func importImpulse(_ url: URL) {
        do {
            _ = try ImpulseResponse.load(url, sampleRate: engineInfo.sampleRate, normalize: false)     // validate before copying
            let target = store.impulses.appendingPathComponent(url.lastPathComponent)
            if target.standardizedFileURL != url.standardizedFileURL { try? FileManager.default.removeItem(at: target); try FileManager.default.copyItem(at: url, to: target) }
            impulseKey = ""
            sound.convolution.fileName = url.lastPathComponent; sound.convolution.enabled = true
            reloadImpulse()
        } catch { message = .init(title: "The impulse response could not be loaded", body: error.localizedDescription) }
    }
    private func reloadImpulse() {
        guard started else { return }
        let c = sound.convolution, rate = engineInfo.sampleRate, key = "\(c.fileName ?? "")|\(c.enabled)|\(c.normalize)|\(rate)"
        guard key != impulseKey else { return }
        impulseKey = key; impulseError = nil
        guard let name = c.fileName else { impulseInfo = nil; engine.perform { st_kernel_set_impulse($0, nil, nil, 0) }; return }
        let url = store.impulses.appendingPathComponent(name)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try ImpulseResponse.load(url, sampleRate: rate, normalize: c.normalize) }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard key == self.impulseKey else { return }
                switch result {
                case .success(let ir):
                    self.impulseInfo = ir.info
                    self.engine.perform { kernel in
                        if c.enabled { _ = ir.left.withUnsafeBufferPointer { l in ir.right.withUnsafeBufferPointer { r in st_kernel_set_impulse(kernel, l.baseAddress, r.baseAddress, Int32(l.count)) } } }
                        else { st_kernel_set_impulse(kernel, nil, nil, 0) }
                    }
                case .failure(let e): self.impulseInfo = nil; self.impulseError = e.localizedDescription; self.engine.perform { st_kernel_set_impulse($0, nil, nil, 0) }
                }
            } }
        }
    }

    // MARK: Automation

    private func evaluateAutomation() {
        guard started else { return }
        let context = AutomationContext(runningApps: Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)), outputKey: engineInfo.device?.key, outputTransport: engineInfo.device?.transport)
        let winner = settings.automationEnabled ? AutomationResolver.winner(rules, in: context, presets: Set(presets.map(\.id))) : nil
        guard winner?.id != activeRule?.id || winner?.presetID != activeRule?.presetID else { return }
        if let winner, let p = presets.first(where: { $0.id == winner.presetID }) {
            if soundBeforeAutomation == nil { soundBeforeAutomation = (sound.eq, sound.presetEffects, activePresetID) }
            sound.apply(p); activePresetID = p.id
            if settings.notifications { Notifier.post("\(p.name) preset", winner.summary) }
        } else if let before = soundBeforeAutomation {
            sound.eq = before.eq; sound.presetEffects = before.effects; activePresetID = before.preset; soundBeforeAutomation = nil
        }
        activeRule = winner
    }
    /// What currently determines the sound, for display.
    var activeProfileDescription: String {
        if let previewing { return "Previewing \(previewing.name)" }
        let name = activePreset.map { $0.name + (isPresetModified ? " (edited)" : "") } ?? "Custom"
        if let r = activeRule { return "\(name) · \(r.summary)" }
        if let k = loadedDeviceProfile, let p = deviceProfiles[k] { return "\(name) · \(p.name) profile" }
        return name
    }

    // MARK: Files

    func exportPresets(_ list: [Preset]) {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = (list.count == 1 ? list[0].name : "SawTone Presets") + ".json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try PresetLibrary.export(list).write(to: url, options: .atomic) } catch { message = .init(title: "The presets could not be exported", body: error.localizedDescription) }
    }
    func importPresets() {
        for url in open([.json], multiple: true) {
            do { presets += try PresetLibrary.importing(Data(contentsOf: url), into: presets) } catch { message = .init(title: "“\(url.lastPathComponent)” could not be imported", body: error.localizedDescription) }
        }
    }
    func backupConfiguration() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "SawTone Backup.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try store.write(configuration, to: url) } catch { message = .init(title: "The backup could not be saved", body: error.localizedDescription) }
    }
    func restoreConfiguration() {
        guard let url = open([.json]).first else { return }
        do { let (c, _) = try store.read(url); store.saveNow(configuration); _ = try? store.backup(label: "before-restore"); adopt(c) }
        catch { message = .init(title: "The backup could not be restored", body: error.localizedDescription) }
    }
    func resetApplication() { store.saveNow(configuration); _ = try? store.backup(label: "before-reset"); adopt(Configuration()); activePresetID = presets.first?.id }
    func adopt(_ c: Configuration) {
        previewing = nil; soundBeforeAutomation = nil; activeRule = nil
        presets = c.presets; headphones = c.headphones; sound = c.sound; master = c.master; bypass = c.bypass; activePresetID = c.activePresetID
        deviceProfiles = c.deviceProfiles; appSettings = c.apps; rules = c.rules; settings = c.settings
        headphoneByOutput = c.headphoneByOutput
        guard let key = currentOutput?.key else { return }
        if let choice = headphoneByOutput[key] { sound.headphone = choice } else { headphoneByOutput[key] = sound.headphone }
    }
    func open(_ types: [UTType], multiple: Bool = false) -> [URL] {
        let panel = NSOpenPanel(); panel.allowedContentTypes = types; panel.allowsMultipleSelection = multiple; panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.urls : []
    }
}
