import AVFoundation
import XCTest
@testable import SawTone

final class ModelTests: XCTestCase {
    private var folder: URL!
    override func setUp() { folder = FileManager.default.temporaryDirectory.appendingPathComponent("sawtone-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testEqualizerAlwaysHasTenValidBands() {
        var e = EQSettings(); XCTAssertEqual(e.left.map(\.frequency), [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]); XCTAssertTrue(e.left.allSatisfy { $0.q == 1 && $0.gain == 0 && $0.enabled })
        e.update(2, channel: .left) { $0.frequency = 5; $0.gain = 99; $0.q = 0 }; XCTAssertEqual(e.left[2], EQBand(frequency: 20, gain: 24, q: 0.1)); XCTAssertEqual(e.right[2], e.left[2])
        e.update(2, channel: .left) { $0.frequency = .nan; $0.gain = .infinity }; XCTAssertEqual(e.left[2].frequency, 125); XCTAssertEqual(e.left[2].gain, 0)
        e.left.append(EQBand(frequency: 440)); e.right.removeAll(); let v = e.validated(); XCTAssertEqual(v.left.count, 10); XCTAssertEqual(v.right.count, 10)
        e = EQSettings(); e.linked = false; e.update(0, channel: .right) { $0.gain = 5 }; XCTAssertEqual(e.left[0].gain, 0); e.copy(from: .right); XCTAssertEqual(e.left[0].gain, 5)
    }
    func testNumberParsing() {
        XCTAssertEqual(Format.parse("1.5 kHz"), 1500); XCTAssertEqual(Format.parse("1k"), 1000); XCTAssertEqual(Format.parse("-3,5 dB"), -3.5); XCTAssertEqual(Format.parse("80 %", percent: true), 0.8); XCTAssertNil(Format.parse("abc")); XCTAssertNil(Format.parse(""))
        for f in EQBand.defaultFrequencies { XCTAssertEqual(Format.parse(Format.hz(f)), f); XCTAssertEqual(Format.parse(Format.shortHz(f)), f) }
    }
    func testVolumeKnob() {
        XCTAssertEqual(VolumeKnob.gain(position: 0.75), 0); XCTAssertEqual(VolumeKnob.gain(position: 1), 12); XCTAssertEqual(VolumeKnob.gain(position: 0), -60); XCTAssertEqual(VolumeKnob.percentToGain(0.5), -12.04, accuracy: 0.01)
        for g in [-50.0, -12, -1, 0, 6, 12] { XCTAssertEqual(VolumeKnob.gain(position: VolumeKnob.position(gain: g)), g, accuracy: 1e-9) }
    }
    func testFactoryPresets() {
        let names = ["Flat", "Bass Boost", "Deep Bass", "Rock", "Metal", "Jazz", "Classical", "Acoustic", "Pop", "Electronic", "Vocal", "Podcast", "Movie", "Gaming", "Night Listening", "Warm Sound", "Bright Sound", "Studio Neutral"]
        XCTAssertEqual(FactoryPresets.all.map(\.name), names); XCTAssertEqual(Set(FactoryPresets.all.map(\.id)).count, 18)
        for p in FactoryPresets.all { XCTAssertEqual(p.eq.left.count, 10); XCTAssertLessThan(FrequencyResponse.combined(p.eq, at: FrequencyResponse.grid(), sampleRate: 48000).max()!, 3, "\(p.name) is likely to clip") }
    }
    func testPresetFilesRoundTrip() throws {
        var eq = EQSettings(); eq.linked = false; for i in 0..<10 { eq.update(i, channel: .left) { $0 = EQBand(frequency: 100 + Double(i) * 50, gain: Double(i) - 5, q: 0.5 + Double(i) * 0.3, enabled: i % 2 == 0) }; eq.update(i, channel: .right) { $0.gain = 2 } }
        var fx = EffectsSettings(); fx.compressor.enabled = true; fx.compressor.ratio = 7
        let back = try PresetLibrary.importing(PresetLibrary.export([Preset(name: "Mine", eq: eq, effects: fx)]), into: [Preset(name: "mine", eq: EQSettings())])
        XCTAssertEqual(back[0].eq, eq); XCTAssertEqual(back[0].effects, fx); XCTAssertEqual(back[0].name, "Mine 2"); XCTAssertFalse(back[0].isFactory)
        XCTAssertThrowsError(try PresetLibrary.importing(Data("{}".utf8), into: [])); XCTAssertThrowsError(try PresetLibrary.importing(Data(#"{"format":"sawtone-presets","version":99,"presets":[{}]}"#.utf8), into: []))
        XCTAssertThrowsError(try PresetLibrary.importing(Data(#"{"format":"sawtone-presets","version":2,"presets":[{"name":"x","eq":{"left":[]}}]}"#.utf8), into: []))
    }
    func testRestoringFactoryPresetsKeepsCustomOnes() { var p = FactoryPresets.all; p[3].name = "Broken"; p.remove(at: 0); p.append(Preset(name: "Mine", eq: EQSettings())); let r = PresetLibrary.restoringFactory(p); XCTAssertEqual(r.count, 19); XCTAssertEqual(r[3].name, "Rock"); XCTAssertEqual(r.last?.name, "Mine") }

    func testConfigurationSurvivesRestart() {
        let store = ConfigurationStore(folder: folder); XCTAssertEqual(store.load().1, .fresh); var c = Configuration()
        c.sound.eq.update(3, channel: .left) { $0 = EQBand(frequency: 333, gain: -7.5, q: 2.25, enabled: false) }; c.master.gain = -8; c.apps["com.spotify.client"] = .init(name: "Spotify", gain: -6, processing: .preset, presetID: c.presets[3].id)
        c.deviceProfiles["uid"] = .init(name: "DAC", transport: "usb", sound: c.sound, gain: -3, savedAt: Date(timeIntervalSince1970: 1000)); c.rules = [.init(trigger: .appRunning(bundleID: "us.zoom.xos", name: "Zoom"), presetID: c.presets[10].id), .init(trigger: .outputType(.bluetooth), presetID: c.presets[1].id)]
        c.headphones = [.init(name: "X", source: "Y", preamp: -3, filters: [.init(kind: .lowShelf, frequency: 105, gain: 4, q: 0.7)])]; c.headphoneByOutput = ["uid": .init(enabled: true, profileID: c.headphones[0].id), "other": .init()]; c.sound.apply(c.presets[11])
        store.saveNow(c); let (back, outcome) = ConfigurationStore(folder: folder).load(); XCTAssertEqual(outcome, .loaded); XCTAssertEqual(back, c)
    }
    func testMigrationFromVersionOneMakesABackup() throws {
        let store = ConfigurationStore(folder: folder)
        try Data(#"{"sound":{"eq":{"enabled":true,"gains":[1,2,3,4,5,6,7,8,9,10],"frequencies":[40,62,125,250,500,1000,2000,4000,8000,16000]}},"master":{"volume":0.5},"presets":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Old","eq":{"gains":[3,0,0,0,0,0,0,0,0,0]}}]}"#.utf8).write(to: store.file)
        let (c, outcome) = store.load(); XCTAssertEqual(outcome, .migrated(from: 1)); XCTAssertEqual(c.sound.eq.left.map(\.gain), (1...10).map(Double.init)); XCTAssertEqual(c.sound.eq.left[0].frequency, 40); XCTAssertEqual(c.sound.eq.left[0].q, 1)
        XCTAssertEqual(c.master.gain, -6.02, accuracy: 0.01); XCTAssertEqual(c.presets.first?.eq.left[0].gain, 3); XCTAssertEqual(store.availableBackups().filter { $0.lastPathComponent.contains("schema-v1") }.count, 1)
    }
    func testDamagedAndFutureFiles() throws {
        let store = ConfigurationStore(folder: folder); var c = Configuration(); c.master.gain = -9; store.saveNow(c); _ = try store.backup(label: "good"); try Data("{ not json".utf8).write(to: store.file)
        let (back, outcome) = store.load(); guard case .recovered = outcome else { return XCTFail("\(outcome)") }; XCTAssertEqual(back.master.gain, -9)
        try Data(#"{"schemaVersion":99,"sound":{}}"#.utf8).write(to: store.file); XCTAssertThrowsError(try store.read(store.file))
        try Data(#"{"schemaVersion":2,"sound":{"eq":{"preamp":-3}}}"#.utf8).write(to: store.file); XCTAssertEqual(store.load().0.sound.eq.preamp, -3, "missing keys fall back to defaults")
    }
    func testAutoEQImport() throws {
        let t = "Preamp: -6.2 dB\r\nFilter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.70\r\nFilter 2: ON PK Fc 2470 Hz Gain -3.7 dB Q 0.94\r\nFilter 3: OFF PK Fc 100 Hz Gain 1 dB Q 1\r\nFilter 4: ON HSC Fc 10000 Hz Gain 2.5 dB Q 0.70\r\n"
        let p = try AutoEQParser.parse(t, name: "Test"); XCTAssertEqual(p.preamp, -6.2); XCTAssertEqual(p.filters, [.init(kind: .lowShelf, frequency: 105, gain: 5.5, q: 0.7), .init(kind: .peaking, frequency: 2470, gain: -3.7, q: 0.94), .init(kind: .highShelf, frequency: 10000, gain: 2.5, q: 0.7)])
        XCTAssertEqual(try AutoEQParser.parse(AutoEQParser.export(p), name: "Test").filters, p.filters)
        for bad in ["", "GraphicEQ: 20 -5; 21 -4", "Filter 1: ON XX Fc 1 Hz Gain 1 dB", "Filter 1: ON PK Fc 99999 Hz Gain 1 dB Q 1"] { XCTAssertThrowsError(try AutoEQParser.parse(bad, name: "x"), bad) }
    }
    func testBundledHeadphones() throws {
        let db = HeadphoneDatabase.bundled; XCTAssertEqual(db.models.count, 4738); XCTAssertEqual(Set(db.models.map(\.id)).count, db.models.count); XCTAssertTrue(db.license.contains("MIT")); XCTAssertTrue(db.license.contains("Jaakko Pasanen"))
        for m in db.models { let p = try XCTUnwrap(db.profile(m.id), m.name); XCTAssertEqual(p.filters.count, 10, m.name); XCTAssertTrue(p.preamp <= 0 && p.preamp > -30, m.name); XCTAssertTrue(p.filters.allSatisfy { (10...24000).contains($0.frequency) && abs($0.gain) <= 30 && $0.q > 0 }, m.name); XCTAssertFalse(m.source.isEmpty, m.name) }
        // Settings refer to a model by its ID, so it has to stay the same in every version.
        let k612 = try XCTUnwrap(db.models.first { $0.name == "AKG K612 Pro" }); XCTAssertEqual(HeadphoneDatabase.bundled.profile(k612.id)?.name, "AKG K612 Pro"); XCTAssertNil(db.profile(UUID()))
    }

    // MARK: Presets, effects and headphones stay apart

    func testPresetsLeaveOwnEffectsAndHeadphonesAlone() throws {
        func preset(_ key: String) throws -> Preset { try XCTUnwrap(FactoryPresets.all.first { $0.factoryKey == key }) }
        var s = SoundProfile(); s.headphone = .init(enabled: true, profileID: UUID()); s.channels.balance = 0.3; let headphone = s.headphone
        s.edit(effects: { var fx = s.allEffects; fx.bass.enabled = true; fx.bass.gain = 7; return fx }()); XCTAssertEqual(s.allEffects.activeNames, ["Bass Boost"]); let own = s.effects
        for p in FactoryPresets.all { s.apply(p); XCTAssertEqual(s.headphone, headphone, p.name); XCTAssertEqual(s.effects, own, p.name); XCTAssertTrue(s.allEffects.bass.enabled, p.name); XCTAssertEqual(s.channels.balance, 0.3, p.name); XCTAssertTrue(s.matches(p), p.name) }
        // What a preset brings along is heard while it is active and the equalizer is on, and then goes away again.
        s.apply(try preset("podcast")); XCTAssertTrue(s.allEffects.voice.enabled && s.allEffects.compressor.enabled && s.allEffects.bass.enabled)
        s.eq.enabled = false; XCTAssertEqual(s.allEffects, own); XCTAssertEqual(s.headphone, headphone); s.eq.enabled = true; XCTAssertTrue(s.allEffects.voice.enabled)
        s.apply(try preset("gaming")); XCTAssertTrue(s.allSpatial.enabled); XCTAssertFalse(s.allEffects.voice.enabled); XCTAssertFalse(s.spatial.enabled)
        s.apply(try preset("jazz")); XCTAssertFalse(s.allSpatial.enabled); XCTAssertEqual(s.allEffects, own)
        // An effect of the preset that the user changes becomes the user's own and stays.
        s.apply(try preset("podcast")); s.edit(effects: { var fx = s.allEffects; fx.voice.presence = 4; return fx }()); XCTAssertFalse(s.matches(try preset("podcast")))
        s.apply(try preset("jazz")); XCTAssertTrue(s.allEffects.voice.enabled); XCTAssertEqual(s.allEffects.voice.presence, 4); XCTAssertFalse(s.allEffects.compressor.enabled)
        // Choosing a preset is an instruction to hear it.
        s.eq.enabled = false; s.apply(try preset("rock")); XCTAssertTrue(s.eq.enabled)
    }
    @MainActor func testChoosingPresetsInTheApp() throws {
        let m = AppModel(store: ConfigurationStore(folder: folder)); func id(_ key: String) throws -> UUID { try XCTUnwrap(m.presets.first { $0.factoryKey == key }?.id) }
        let headphone = HeadphoneSelection(enabled: true, profileID: HeadphoneDatabase.bundled.models[100].id); m.sound.headphone = headphone; m.effects.treble.enabled = true
        for p in m.presets { m.applyPreset(p.id); XCTAssertEqual(m.sound.headphone, headphone, p.name); XCTAssertTrue(m.effects.treble.enabled, p.name); XCTAssertFalse(m.isPresetModified, p.name); XCTAssertEqual(m.sound.eq.bands(.left).map(\.gain), p.eq.validated().bands(.left).map(\.gain), p.name); XCTAssertEqual(m.sound.eq.preamp, p.eq.validated().preamp, p.name) }
        XCTAssertEqual(m.selectedHeadphone?.name, HeadphoneDatabase.bundled.models[100].name)
        m.applyPreset(try id("podcast")); XCTAssertEqual(Set(m.effectsFromPreset), ["Voice", "Compressor"])
        m.effects.compressor.enabled = false; XCTAssertTrue(m.isPresetModified); XCTAssertEqual(m.effectsFromPreset, ["Voice"])
        // A preset of one's own holds everything that is heard, except the headphone correction.
        m.saveAsPreset("Mine"); XCTAssertFalse(m.isPresetModified); m.applyPreset(try id("flat")); m.effects.treble.enabled = false; XCTAssertEqual(m.effects.activeNames, [])
        m.applyPreset(try XCTUnwrap(m.presets.first { $0.name == "Mine" }?.id)); XCTAssertEqual(Set(m.effects.activeNames), ["Voice", "Treble"]); XCTAssertEqual(m.sound.headphone, headphone)
    }
    @MainActor func testEveryOutputKeepsItsHeadphones() throws {
        let m = AppModel(store: ConfigurationStore(folder: folder)), all = HeadphoneDatabase.bundled.models
        func plug(_ uid: String, _ t: DeviceTransport) { var i = m.engineInfo; i.device = OutputDevice(uid: uid, transport: t); m.engineChanged(i) }
        let sony = HeadphoneSelection(enabled: true, profileID: all[10].id), buds = HeadphoneSelection(enabled: true, profileID: all[20].id)
        // One device with a speaker and a jack counts as two outputs.
        plug("built-in", .headphones); m.sound.headphone = sony
        plug("built-in", .builtIn); XCTAssertFalse(m.sound.headphone.enabled, "speakers get no correction"); XCTAssertNil(m.sound.headphone.profileID)
        plug("bluetooth", .bluetooth); m.sound.headphone = buds; m.applyPreset(try XCTUnwrap(m.presets.first { $0.factoryKey == "jazz" }?.id))
        plug("built-in", .headphones); XCTAssertEqual(m.sound.headphone, sony); XCTAssertEqual(m.activePreset?.factoryKey, "jazz", "only the correction changes")
        plug("bluetooth", .bluetooth); XCTAssertEqual(m.sound.headphone, buds); m.sound.headphone.enabled = false
        plug("built-in", .builtIn); plug("bluetooth", .bluetooth); XCTAssertEqual(m.sound.headphone, .init(enabled: false, profileID: all[20].id), "switched off stays off")
    }
    @MainActor func testNewHeadphoneProfile() {
        let m = AppModel(store: ConfigurationStore(folder: folder))
        m.newHeadphoneProfile()
        XCTAssertEqual(m.headphones.count, 1)
        let p = m.headphones[0]
        XCTAssertEqual(p.name, "New profile"); XCTAssertEqual(p.source, "Custom"); XCTAssertEqual(p.preamp, 0)
        XCTAssertEqual(p.filters, [.init(kind: .peaking, frequency: 1000, gain: 0, q: 1)])
        XCTAssertEqual(m.sound.headphone, .init(enabled: true, profileID: p.id)); XCTAssertEqual(m.selectedHeadphone?.id, p.id)
        m.newHeadphoneProfile(); XCTAssertEqual(m.headphones[1].name, "New profile 2"); XCTAssertEqual(m.selectedHeadphone?.id, m.headphones[1].id)
    }
    func testLicensesAreInTheApp() async {
        let text = await AboutPanel.text; XCTAssertTrue(text.contains("PolyForm Noncommercial")); XCTAssertTrue(text.contains("Copyright (c) 2018-2022 Jaakko Pasanen")); XCTAssertTrue(text.contains("Permission is hereby granted"))
    }
    /// Before version 1.1.1 a preset wrote its effects over the user's own.
    func testMigrationTakesPresetEffectsApart() throws {
        let store = ConfigurationStore(folder: folder); var c = Configuration(); let podcast = try XCTUnwrap(c.presets.first { $0.factoryKey == "podcast" })
        c.sound.eq = podcast.eq; c.sound.effects = try XCTUnwrap(podcast.effects); c.sound.effects.bass.enabled = true; c.activePresetID = podcast.id
        c.deviceProfiles["x"] = .init(name: "X", transport: "usb", sound: c.sound, gain: 0, savedAt: Date(timeIntervalSince1970: 1000)); store.saveNow(c)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.file)) as? [String: Any]); old["schemaVersion"] = 2; old["headphoneByOutput"] = nil; old["plugins"] = [["name": "P", "manufacturer": "M"]]
        try JSONSerialization.data(withJSONObject: old).write(to: store.file)
        let (new, outcome) = store.load(); XCTAssertEqual(outcome, .migrated(from: 2)); XCTAssertEqual(new.sound.effects.activeNames, ["Bass Boost"]); XCTAssertEqual(new.sound.allEffects, c.sound.effects, "it sounds as before"); XCTAssertTrue(new.sound.matches(podcast))
        XCTAssertEqual(new.deviceProfiles["x"]?.sound.effects.activeNames, ["Bass Boost"]); XCTAssertEqual(new.deviceProfiles["x"]?.sound.allEffects, c.sound.effects); XCTAssertEqual(store.availableBackups().filter { $0.lastPathComponent.contains("schema-v2") }.count, 1)
        store.saveNow(new); XCTAssertEqual(store.load().1, .loaded); XCTAssertEqual(store.load().0, new)
    }
    func testSettingsMoveOverFromTheOldName() throws {
        let previous = folder.appendingPathComponent("SONORA"), next = folder.appendingPathComponent("SawTone"), old = ConfigurationStore(folder: previous)
        var c = Configuration(); c.master.gain = -4; c.settings.latencySetups["speakers"] = .init(route: .stream, frames: 32); c.presets.append(Preset(name: "Mine", eq: EQSettings())); old.saveNow(c); try Data([1, 2, 3]).write(to: old.impulses.appendingPathComponent("room.wav"))
        let new = ConfigurationStore(folder: next, previous: previous); XCTAssertTrue(new.movedIn); XCTAssertEqual(new.load().0, c); XCTAssertEqual(try Data(contentsOf: new.impulses.appendingPathComponent("room.wav")).count, 3); XCTAssertTrue(FileManager.default.fileExists(atPath: old.file.path), "the old folder stays")
        // Only once: from then on the new folder counts.
        c.master.gain = -20; old.saveNow(c); let again = ConfigurationStore(folder: next, previous: previous); XCTAssertFalse(again.movedIn); XCTAssertEqual(again.load().0.master.gain, -4)
        XCTAssertFalse(ConfigurationStore(folder: folder.appendingPathComponent("fresh"), previous: folder.appendingPathComponent("nothing")).movedIn)
    }
    func testPresetFilesFromTheOldNameOpen() throws {
        let text = String(decoding: try PresetLibrary.export([Preset(name: "Mine", eq: EQSettings(gains: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]))]), as: UTF8.self); XCTAssertTrue(text.contains("sawtone-presets"))
        let old = text.replacingOccurrences(of: "sawtone-presets", with: "sonora-presets"); XCTAssertEqual(try PresetLibrary.importing(Data(old.utf8), into: []).first?.eq.left.map(\.gain), (1...10).map(Double.init))
    }

    func testAutomationHasOneWinner() {
        let a = UUID(), b = UUID(); var rules: [AutomationRule] = [.init(trigger: .appRunning(bundleID: "zoom", name: "Zoom"), presetID: a), .init(trigger: .outputType(.bluetooth), presetID: b), .init(trigger: .outputDevice(uid: "x", name: "X"), presetID: a)]
        let c = AutomationContext(runningApps: ["zoom"], outputKey: "x", outputTransport: .bluetooth); func win(_ c: AutomationContext, _ p: Set<UUID> = [a, b]) -> UUID? { AutomationResolver.winner(rules, in: c, presets: p)?.id }
        XCTAssertEqual(win(c), rules[0].id); rules[0].enabled = false; XCTAssertEqual(win(c), rules[1].id); XCTAssertEqual(win(c, [a]), rules[2].id, "rules pointing at deleted presets are skipped"); XCTAssertNil(win(.init()))
    }
    /// Core Audio can block for minutes behind a permission dialog. Quit and Emergency Bypass must not wait for it.
    func testStopReturnsWhenCoreAudioIsStuck() {
        let engine = SystemAudioEngine(), release = DispatchSemaphore(value: 0); engine.perform { _ in release.wait() }
        let t = Date(); XCTAssertFalse(engine.stopNow(timeout: 0.5)); XCTAssertLessThan(Date().timeIntervalSince(t), 1); release.signal(); XCTAssertTrue(engine.stopNow()); XCTAssertEqual(engine.currentInfo().state, .off)
    }
    func testTapPlanning() {
        func app(_ id: String, _ p: [UInt32]) -> AudioApp { AudioApp(id: id, name: id, path: nil, processes: p, isPlaying: true, isBackground: false) }
        var planner = TapPlanner(); let apps = [app("a", [1]), app("b", [2, 3]), app("c", [4])]
        XCTAssertEqual(planner.plan(apps: apps, settings: [:]), TapPlan())
        var p = planner.plan(apps: apps, settings: ["b": .init(name: "b", gain: -6), "c": .init(name: "c", processing: .excluded)]); XCTAssertEqual(p.apps, [.init(key: "b", source: 1, processes: [2, 3])]); XCTAssertEqual(p.excluded, [4]); XCTAssertEqual(p.globalExclusions, [2, 3, 4])
        let again = planner.plan(apps: apps, settings: [:]); XCTAssertEqual(again.apps.map(\.key), ["b"], "slots are kept for the session")
        p = planner.plan(apps: [app("b", [2, 3, 9])], settings: ["b": .init(name: "b", gain: -6)]); XCTAssertTrue(p.sameShape(as: again)); XCTAssertNotEqual(p, again)
        let many = (0..<40).map { app("m\($0)", [UInt32(100 + $0)]) }; XCTAssertEqual(planner.plan(apps: many, settings: Dictionary(uniqueKeysWithValues: many.map { ($0.id, AppMixSettings(name: "", muted: true)) })).apps.count, TapPlanner.capacity - 1)
    }
    func testHelperProcessesBelongToTheirApp() { XCTAssertEqual(AudioAppResolver.outermostApp("/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"), "/Applications/Google Chrome.app"); XCTAssertNil(AudioAppResolver.outermostApp("/usr/bin/afplay")) }

    func testImpulseResponseLoading() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ name: String, rate: Double, channels: AVAudioChannelCount, frames: Int, _ value: (Int) -> Float) throws -> URL {
            let url = folder.appendingPathComponent(name), f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!, b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(frames))!; b.frameLength = AVAudioFrameCount(frames)
            for c in 0..<Int(channels) { for i in 0..<frames { b.floatChannelData![c][i] = value(i) } }
            var s = f.settings; s[AVLinearPCMIsNonInterleaved] = false; try AVAudioFile(forWriting: url, settings: s).write(from: b); return url
        }
        let ir = try write("a.wav", rate: 44100, channels: 1, frames: 4410) { $0 == 100 ? 0.5 : 0 }
        let same = try ImpulseResponse.load(ir, sampleRate: 44100, normalize: false); XCTAssertEqual(same.info.frames, 4410); XCTAssertEqual(same.left[100], 0.5, accuracy: 1e-4); XCTAssertEqual(same.left, same.right)
        let up = try ImpulseResponse.load(ir, sampleRate: 96000, normalize: false); XCTAssertEqual(Double(up.info.frames), 9600, accuracy: 60); XCTAssertEqual(up.left.reduce(0, +), 0.5, accuracy: 0.02, "DC gain is preserved across resampling")
        XCTAssertEqual(try ImpulseResponse.load(ir, sampleRate: 44100, normalize: true).left[100], 1, accuracy: 1e-3)
        XCTAssertThrowsError(try ImpulseResponse.load(try write("s.wav", rate: 48000, channels: 1, frames: 100) { _ in 0 }, sampleRate: 48000, normalize: true)); XCTAssertThrowsError(try ImpulseResponse.load(try write("l.wav", rate: 8000, channels: 1, frames: 8000 * 7) { _ in 0.1 }, sampleRate: 48000, normalize: true))
        let junk = folder.appendingPathComponent("j.wav"); try Data("nope".utf8).write(to: junk); XCTAssertThrowsError(try ImpulseResponse.load(junk, sampleRate: 48000, normalize: true)); XCTAssertThrowsError(try ImpulseResponse.load(folder.appendingPathComponent("x.mp3"), sampleRate: 48000, normalize: true))
    }

    // MARK: Latency

    private func noise(_ n: Int) -> [Float] { LatencyTest.noise(seconds: 1 + n / 48000, rate: 48000).dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self).prefix(n)).map { Float($0) / 32768 } } }

    func testDelayAnalysis() {
        let x = noise(48000), late = [Float](repeating: 0, count: 1147) + x.dropLast(1147).map { $0 * 0.5 }
        let clean = DelayAnalysis.compare(original: x, played: late, limit: 12000); XCTAssertEqual(Set(clean.delays), [1147]); XCTAssertEqual(clean.damaged, 0); XCTAssertGreaterThan(clean.compared, 100)
        let early = Array(x.dropFirst(300)) + [Float](repeating: 0, count: 300), ahead = DelayAnalysis.compare(original: x, played: early, limit: 12000); XCTAssertEqual(Set(ahead.delays), [-300]); XCTAssertEqual(ahead.damaged, 0)
        var hole = late; for i in 9000..<9064 { hole[i] = 0 }; let found = DelayAnalysis.compare(original: x, played: hole, limit: 12000).damaged; XCTAssertTrue((1...2).contains(found), "\(found)")
        XCTAssertTrue(DelayAnalysis.compare(original: x, played: [Float](repeating: 0, count: 48000), limit: 12000).delays.isEmpty)
    }
    /// Capture and playback on two devices: the ring between them must neither lose nor repeat a sample, whatever the order of the callbacks.
    func testSplitRouteIsSampleExact() {
        for (capture, play) in [(128, 128), (512, 128), (100, 128), (32, 64)] {
            let kernel: OpaquePointer = st_kernel_create(), io: OpaquePointer = st_io_create(kernel); defer { st_io_destroy(io); st_kernel_destroy(kernel) }
            st_kernel_prepare(kernel, 48000, 4096); var p = KernelParameters.build(sound: .init(), master: .init(), bypass: true, headphone: nil); st_kernel_set_params(kernel, &p); st_kernel_set_gate(kernel, true); st_kernel_snap(kernel)
            var layout = STIOLayout(); layout.tapCount = 1; layout.outputChannel.1 = 1; st_io_configure(io, layout, 48000)
            let x = noise(60000); var y: [Float] = [], sent = 0, calls = 0
            func late() -> Int { calls += 1; return calls % 3 == 0 ? play / 4 : 0 }
            var input = [Float](repeating: 0, count: capture * 2), output = [Float](repeating: 0, count: play * 2)
            while sent + capture <= x.count {
                for i in 0..<capture { input[2 * i] = x[sent + i]; input[2 * i + 1] = x[sent + i] }; sent += capture
                input.withUnsafeMutableBytes { b in var l = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: 2, mDataByteSize: UInt32(b.count), mData: b.baseAddress)); var t = AudioTimeStamp(); var none = AudioBufferList(), t2 = t, t3 = t; _ = st_io_capture_proc(0, &t, &l, &t2, &none, &t3, UnsafeMutableRawPointer(io)) }
                // Every third playback is a quarter of a buffer late.
                while y.count + play + late() <= sent {
                    output.withUnsafeMutableBytes { b in var l = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: 2, mDataByteSize: UInt32(b.count), mData: b.baseAddress)); var t = AudioTimeStamp(); var none = AudioBufferList(), t2 = t, t3 = t; _ = st_io_play_proc(0, &t, &none, &t2, &l, &t3, UnsafeMutableRawPointer(io)) }
                    for i in 0..<play { y.append(output[2 * i]) }
                }
            }
            // The first sound comes out after a few buffers of settling, and possibly ahead of the frame count of `y`.
            let r = DelayAnalysis.compare(original: Array(x.dropFirst(16000)), played: Array(y.dropFirst(15000)), limit: 2000)
            XCTAssertEqual(Set(r.delays).count, 1, "\(capture)/\(play): \(r.delays)"); XCTAssertEqual(r.damaged, 0, "\(capture)/\(play)"); XCTAssertGreaterThan(r.compared, 500)
        }
    }
    /// Plays `power(t)` through the guard's two decisions, as the engine does. `share` of it reaches the engine until the
    /// repair that works, the first one unless `repairs` says otherwise. The new tap hears everything, `late` seconds later. Returns when something was found missing.
    private func alarms(_ seconds: Double, late: Double = 0.06, repairs: Int = 1, share: (Double) -> Double = { _ in 1 }, holes: (Double) -> Bool = { _ in false }, everywhere: Bool = false, badReferences: Int = 0, _ power: (Double) -> Double) -> (found: [Double], checks: Int) {
        var mine: UInt32 = 0, theirs: UInt32 = 0 // about 100 holes a second, in the new tap only if `everywhere`
        var watch = SoundWatch(), check: SoundCheck?, heard = 0.0, reference = 0.0, began = 0.0, found: [Double] = [], checks = 0
        for step in 0..<Int(seconds * 1000) {
            let t = Double(step) / 1000; heard += power(t) * (found.count < repairs ? share(t) : 1) / 1000
            if check != nil, t - began > 0.05 + late { let damaged = checks <= badReferences; reference += power(t - late) * (damaged ? 0.4 : 1) / 1000; if damaged, step % 10 == 0 { theirs += 1 } }
            if step % 10 == 0, holes(t) { if found.count < repairs || everywhere { mine += 1 }; if everywhere, check != nil, t - began > 0.05 + late { theirs += 1 } }
            guard step % 100 == 0 else { continue }
            if var c = check {
                _ = watch.add(time: t, heard: heard, holes: mine, checking: true); let v = c.add(time: t, heard: heard, reference: reference, holes: mine, referenceHoles: theirs); check = v == nil ? c : nil
                if let v { watch.checked(time: t, verdict: v); if v == .missing { found.append(t); watch.repairStarts(level: c.goal) } }
            } else if watch.add(time: t, heard: heard, holes: mine) != nil { watch.checkStarts(time: t); check = SoundCheck(); reference = 0; theirs = 0; began = t; checks += 1 }
        }
        return (found, checks)
    }
    func testMissingSoundIsNoticed() throws {
        for late in [0.02, 0.06, 0.1] { for length in [0.05, 0.13, 0.4, 0.7] { let r = alarms(60, late: late) { $0.truncatingRemainder(dividingBy: 0.77) < length ? 0.02 : 0 }; XCTAssertEqual(r.found, [], "pulses of \(length) s, \(late) s late"); XCTAssertGreaterThan(r.checks, 0, "the routine check") } }
        var seed: UInt64 = 7; let levels = (0..<1000).map { _ -> Double in seed = seed &* 6364136223846793005 &+ 1442695040888963407; return pow(10, -4.5 + 3 * Double(seed >> 33) / Double(1 << 31)) }
        XCTAssertEqual(alarms(100) { levels[Int($0 / 0.12)] }.found, [], "music with large jumps in level")
        XCTAssertEqual(alarms(40) { $0 > 9 && $0 < 9.4 ? 0 : 0.01 }.found, [], "the app itself stutters"); XCTAssertEqual(alarms(40) { $0 > 9 ? 0 : 0.01 }.found, [], "the app stops"); XCTAssertEqual(alarms(40) { _ in 0 }.found, [])
        for (share, limit) in [(0.0, 1.6), (0.5, 2.6), (0.7, 3), (0.8, 5.5)] {
            let r = alarms(60, share: { $0 > 20 ? share : 1 }) { $0 > 20 && $0 < 20.2 ? 0 : 0.0025 }.found
            XCTAssertEqual(r.count, 1, "\(share) of the sound is left"); XCTAssertLessThan(try XCTUnwrap(r.first), 20 + limit, "\(share) of the sound is left")
        }
        // A gap that is over again needs no repair, which would be another click.
        for gap in [0.2, 0.5, 0.8] { for left in [0.0, 0.5] { for k in 0..<6 { let start = 20 + Double(k) * 0.26; XCTAssertEqual(alarms(40, share: { $0 > start && $0 < start + gap ? left : 1 }) { _ in 0.0025 }.found, [], "\(gap) s with \(left) left, from \(start) s") } } }
        // Nothing arrives from the very beginning, for example after the output changed. Sound that only begins late is not that.
        let deaf = alarms(30, repairs: 2, share: { _ in 0 }) { _ in 0.0025 }.found; XCTAssertEqual(deaf.count, 2); XCTAssertLessThan(try XCTUnwrap(deaf.first), 3); XCTAssertLessThan(try XCTUnwrap(deaf.last), 6)
        for k in 0..<60 { let start = Double(k) * 0.11; XCTAssertEqual(alarms(12) { $0 > start ? 0.0025 : 0 }.found, [], "begins at \(start) s"); XCTAssertEqual(alarms(12) { $0 > start && $0 < start + 0.3 ? 0.0025 : 0 }.found, [], "0.3 s of sound at \(start) s") }
        func mixed(_ t: Double) -> Double {
            if t < 8 { return Int(t * 10) % 7 < 2 ? 0.005 : 0 }
            if t < 12.4 { return 0.00125 }
            return t < 12.8 ? 0 : 0.0025
        }
        // A repair that fails is noticed, and one that works is recognized.
        for share in [0.0, 0.5, 0.7] {
            let r = alarms(60, repairs: 2, share: { $0 > 20 ? share : 1 }) { _ in 0.0025 }.found
            XCTAssertEqual(r.count, 2, "\(share) left, the first repair fails"); XCTAssertLessThan((r.last ?? 99) - (r.first ?? 0), 5, "\(share) left, the first repair fails")
        }
        for works in [true, false] {
            var w = SoundWatch(), t = 0.0; w.repairStarts(level: 0.002); while t < 9, w.add(time: t, heard: t * (works ? 0.0025 : 0.001)) == nil { t += 0.1 }
            XCTAssertLessThan(t, 3, "a repair is checked soon"); XCTAssertFalse(w.repairWorked); w.checkStarts(time: t); w.checked(time: t + 1, verdict: works ? .fine : .missing); XCTAssertEqual(w.repairWorked, works)
        }
        // Right after a check. An earlier version ignored drops at that time, and the app was gone for half a minute.
        for k in 0..<20 {
            let lost = 13.6 + Double(k) * 0.15, r = alarms(60, share: { $0 > lost ? 0.5 : 1 }) { mixed($0) }.found
            XCTAssertEqual(r.count, 1, "lost at \(lost) s"); XCTAssertLessThan(try XCTUnwrap(r.first), lost + 9, "lost at \(lost) s")
        }
    }
    /// A damaged tap delivers every buffer with a piece missing. That has to end soon, even when it hardly costs energy.
    func testDamagedSoundIsNoticed() throws {
        for share in [0.97, 0.7, 0.34, 0.09] { for k in 0..<10 {
            let start = 20 + Double(k) * 0.13, r = alarms(60, share: { $0 > start ? share : 1 }, holes: { $0 > start }) { _ in 0.0025 }.found
            XCTAssertEqual(r.count, 1, "\(share) is left"); XCTAssertLessThan(try XCTUnwrap(r.first), start + 1.6, "\(share) is left")
        } }
        XCTAssertEqual(alarms(60, repairs: 2, holes: { $0 > 20 }) { _ in 0.0025 }.found.count, 2, "a repair that does not help is followed by another")
        let own = alarms(120, holes: { _ in true }, everywhere: true) { _ in 0.0025 }; XCTAssertEqual(own.found, [], "the sound itself has holes"); XCTAssertLessThan(own.checks, 15, "and is not checked all the time")
        XCTAssertEqual(alarms(60, holes: { $0 > 20 && $0 < 20.03 }) { _ in 0.0025 }.found, [], "a single dropout"); XCTAssertEqual(alarms(60, holes: { $0 > 20 && $0 < 20.3 }) { _ in 0.0025 }.found, [], "over before a repair could help")
        // The new tap itself is damaged, once or three times: SawTone must not take that for an answer.
        for bad in [1, 3] { let r = alarms(60, share: { $0 > 20 ? 0.5 : 1 }, badReferences: bad) { _ in 0.0025 }.found; XCTAssertEqual(r.count, 1, "\(bad) damaged references"); XCTAssertLessThan(try XCTUnwrap(r.first), 23 + Double(bad) * 4, "\(bad) damaged references") }
        XCTAssertLessThan(alarms(120, badReferences: 1000) { _ in 0.0025 }.checks, 30, "no endless checking")
        // The same on real buffers: a tone, and pieces cut out of it or faded out.
        func count(_ frames: Int, _ cut: (Int) -> Float) -> UInt32 {
            let m: OpaquePointer = st_meter_create(0); defer { st_meter_destroy(m) }
            for b in 0..<(96000 / frames) {
                var x = (0..<frames).flatMap { i -> [Float] in let n = b * frames + i, v = 0.1 * Float(sin(2 * .pi * 440 * Double(n) / 48000)) * cut(n); return [v, v] }
                x.withUnsafeMutableBytes { d in var l = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: 2, mDataByteSize: UInt32(d.count), mData: d.baseAddress)), t = AudioTimeStamp(), none = AudioBufferList(), t2 = t, t3 = t; _ = st_meter_proc(0, &t, &l, &t2, &none, &t3, UnsafeMutableRawPointer(m)) }
            }
            return st_meter_holes(m)
        }
        for frames in [64, 128, 512] {
            XCTAssertEqual(count(frames) { _ in 1 }, 0); XCTAssertEqual(count(frames) { _ in 0 }, 0)
            XCTAssertGreaterThan(count(frames) { $0 % 512 < 40 ? 0 : 1 }, 100, "40 frames of every 512 are missing"); XCTAssertGreaterThan(count(frames) { $0 % 512 < 384 ? 0 : 1 }, 100, "only 128 frames of every 512 arrive")
            XCTAssertLessThan(count(frames) { let n = $0 % 4800; return n < 2400 ? 0 : min(1, Float(n - 2400) / 200, Float(4800 - n) / 200) }, 3, "notes with short fades")
        }
    }
    /// The guard compares waveforms, so it also finds damage that costs hardly any energy.
    func testWaveformsAreCompared() throws {
        var seed: UInt64 = 11, low: Float = 0; func noise(_ n: Int, _ smooth: Float) -> [Float] { (0..<n).map { _ in seed = seed &* 6364136223846793005 &+ 1442695040888963407; low += smooth * (Float(seed >> 40) / Float(1 << 23) - 1 - low); return low * 0.2 } }
        let one = noise(80000, 0.2), two = noise(80000, 0.4), now = 70000
        func compare(late: Int = 700, tolerance: Double = 0.02, _ received: (Int) -> Float) -> SoundMatch? { SoundMatch.compare(engine: ((now - late - SoundMatch.enginePart)..<(now - late)).map(received), reference: ((now - SoundMatch.referencePart)..<now).map { one[$0] + two[$0] }, tolerance: tolerance) }
        for late in [-9000, -300, 0, 512, 9000] { let m = try XCTUnwrap(compare(late: late) { one[$0] + two[$0] }); XCTAssertTrue(m.isSame, "\(late): \(m)"); XCTAssertLessThan(m.rest, 1e-6) }
        XCTAssertTrue(try XCTUnwrap(compare { 0.5 * (one[$0] + two[$0]) }).isSame, "another gain")
        let torn = try XCTUnwrap(compare { ($0 % 512 < 60 ? 0 : one[$0]) + two[$0] }); XCTAssertTrue(torn.isDifferent, "one of two apps loses 60 of 512 frames: \(torn)"); XCTAssertGreaterThan(torn.got, 0.9 * torn.wanted, "which the energy hardly shows")
        XCTAssertTrue(try XCTUnwrap(compare { $0 % 512 < 60 ? one[$0 - 512] + two[$0 - 512] : one[$0] + two[$0] }).isDifferent, "old sound in place of new"); XCTAssertTrue(try XCTUnwrap(compare { one[$0] }).isDifferent, "one app is gone")
        XCTAssertFalse(try XCTUnwrap(compare { $0 > now - 15000 && $0 < now - 14700 ? 0 : one[$0] + two[$0] }).isDifferent, "a single short dropout")
        XCTAssertNil(SoundMatch.compare(engine: .init(repeating: 0, count: SoundMatch.enginePart), reference: .init(repeating: 0, count: SoundMatch.referencePart)), "silence")
        /// Checks steady sound with that comparison and returns the verdict and how long it took.
        func check(_ m: SoundMatch?, comparable: Bool = true, second: Bool = false) -> (SoundCheck.Verdict?, Double) {
            var c = SoundCheck(comparable: comparable, secondOpinion: second), t = 0.0
            while t < 8 { if let v = c.add(time: t, heard: 1 + t * 0.0025 * (m.map { $0.got / $0.wanted } ?? 1), reference: max(0, t - 0.1) * 0.0025, match: t > 0.5 ? m : nil) { return (v, t) }; t += 0.1 }
            return (nil, t)
        }
        let same = SoundMatch(match: 1, rest: 0, damaged: 0, got: 0.0025, wanted: 0.0025); XCTAssertEqual(check(same).0, .fine); XCTAssertLessThan(check(same).1, 0.8, "a perfect match ends the check at once")
        XCTAssertEqual(check(torn).0, .missing); XCTAssertLessThan(check(torn).1, 1.3); XCTAssertEqual(check(torn, comparable: false).0, .fine, "without an earlier perfect match only the energy counts")
        var level = torn; level.got = level.wanted; XCTAssertEqual(check(level).0, .unclear, "either of the two can be the damaged one"); XCTAssertEqual(check(level, second: true).0, .missing); level.got = 1.2 * level.wanted; XCTAssertEqual(check(level, second: true).0, .unclear, "here the new tap is")
        // After a jump of the clock or a dip in the sound there is a check soon, but not again and again.
        var w = SoundWatch(), t = 0.0, times: [Double] = [], ends = -1.0
        while t < 300 { let r = w.add(time: t, heard: t * 0.0025, faults: UInt32(t > 20 ? t * 2 : 0), checking: t < ends); if r != nil { times.append(t); w.checkStarts(time: t); ends = t + 0.5; w.checked(time: ends, verdict: .fine) }; t += 0.1 }
        XCTAssertLessThan(try XCTUnwrap(times.first { $0 > 20 }), 22); XCTAssertLessThan(times.count, 20, "\(times)")
    }
    func testHeadphoneSearch() {
        let all = HeadphoneDatabase.bundled.models; XCTAssertEqual(HeadphoneList.matches(all, "").count, all.count)
        XCTAssertTrue(HeadphoneList.matches(all, "k612 akg").contains { $0.name == "AKG K612 Pro" }, "any order")
        let one = all[7]; XCTAssertTrue(HeadphoneList.matches(all, one.name.lowercased()).contains { $0.id == one.id }); XCTAssertTrue(HeadphoneList.matches(all, "no such headphone").isEmpty)
    }
    func testMeasuredSetupIsUsedOnItsDeviceOnly() {
        let o = SystemAudioEngine.Options(bufferFrames: 512, tuned: ["speakers": .init(route: .split, frames: 64)])
        XCTAssertEqual(o.setup(for: "speakers"), .init(route: .split, frames: 64)); XCTAssertEqual(try? JSONDecoder().decode(LatencySetup.self, from: JSONEncoder().encode(LatencySetup(route: .split, frames: 64, unreportedMs: 3))), .init(route: .split, frames: 64, unreportedMs: 3)); XCTAssertEqual(o.setup(for: "headphones"), .init(route: .mix, frames: 512))
    }
}
