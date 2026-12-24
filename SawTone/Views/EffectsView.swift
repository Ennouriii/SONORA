//  EffectsView.swift — every effect in the order the signal passes through it.
import SwiftUI

struct EffectsView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let borrowed = model.effectsFromPreset
        Page(title: "Effects", actions: { Button("Turn All Off") { var fx = model.effects; for part in EffectPart.all { part.turnOff(&fx) }; model.effects = fx }.buttonStyle(QuietButton()).disabled(model.effects.activeNames.isEmpty) }) {
            if !borrowed.isEmpty, let p = model.activePreset {
                Label("The preset \(p.name) switched on \(borrowed.formatted(.list(type: .and))). This goes off again with the preset, unless you change it here. Effects you switch on yourself always stay.", systemImage: "info.circle")
                    .font(.label).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 370), spacing: 14, alignment: .top)], spacing: 14) { ToneCards(); DynamicsCards() }
            ConvolutionPanel()
        }
    }
}

private struct ToneCards: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        let fx = $model.effects
        EffectCard("Automatic Level", "Evens out quiet and loud material. Holds still during pauses.", fx.leveler.enabled) {
            ParameterSlider(label: "Target level", value: fx.leveler.target, range: -36 ... -8, reset: -18, format: Format.db)
            ParameterSlider(label: "Response speed", value: fx.leveler.speed, range: 0...1, reset: 0.4, step: 0.05, percent: true, format: Format.percent)
            ParameterSlider(label: "Maximum boost", value: fx.leveler.maxGain, range: 0...18, reset: 12, format: Format.db)
            LiveReadout("Current gain") { Format.db(Double($0.meters.levelerGain)) }
        }
        EffectCard("Bass Boost", "Low shelf below the chosen frequency.", fx.bass.enabled) {
            ParameterSlider(label: "Intensity", value: fx.bass.gain, range: 0...15, reset: 6, step: 0.5, format: Format.db)
            ParameterSlider(label: "Frequency", value: fx.bass.frequency, range: 40...250, reset: 90, step: 5, logarithmic: true, format: Format.hz)
        }
        EffectCard("Clarity", "Lifts presence and air, thins out muddiness around 300 Hz.", fx.clarity.enabled) {
            ParameterSlider(label: "Intensity", value: fx.clarity.amount, range: 0...1, reset: 0.5, step: 0.05, percent: true, format: Format.percent)
        }
        EffectCard("Treble", "High shelf above the chosen frequency.", fx.treble.enabled) {
            ParameterSlider(label: "Gain", value: fx.treble.gain, range: -12...12, reset: 4, step: 0.5, format: Format.db)
            ParameterSlider(label: "Frequency", value: fx.treble.frequency, range: 2000...16000, reset: 8000, step: 100, logarithmic: true, format: Format.hz)
        }
        EffectCard("Loudness Compensation", "Adds bass and a little treble as the volume goes down. Follows the macOS volume and SawTone’s output gain.", fx.loudness.enabled) {
            ParameterSlider(label: "Intensity", value: fx.loudness.amount, range: 0...1, reset: 0.6, step: 0.05, percent: true, format: Format.percent)
        }
        EffectCard("Voice Enhancement", "Removes rumble and brings speech forward.", fx.voice.enabled) {
            ParameterSlider(label: "Rumble filter", value: fx.voice.highPass, range: 40...250, reset: 100, step: 5, logarithmic: true, format: Format.hz)
            ParameterSlider(label: "Presence", value: fx.voice.presence, range: 0...10, reset: 4, step: 0.5, format: Format.db)
        }
    }
}

private struct DynamicsCards: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        let fx = $model.effects
        EffectCard("Compressor", "Reduces the distance between loud and quiet.", fx.compressor.enabled) {
            ParameterSlider(label: "Threshold", value: fx.compressor.threshold, range: -50...0, reset: -18, format: Format.db)
            ParameterSlider(label: "Ratio", value: fx.compressor.ratio, range: 1...20, reset: 3, step: 0.5, logarithmic: true, format: { String(format: "%.1f : 1", $0) })
            ParameterSlider(label: "Attack", value: fx.compressor.attack, range: 0.1...100, reset: 10, logarithmic: true, format: { String(format: "%.1f ms", $0) })
            ParameterSlider(label: "Release", value: fx.compressor.release, range: 10...1000, reset: 120, step: 10, logarithmic: true, format: { String(format: "%.0f ms", $0) })
            ParameterSlider(label: "Makeup gain", value: fx.compressor.makeup, range: 0...18, reset: 3, step: 0.5, format: Format.db)
            ReductionMeter { $0.compressorReduction }
        }
        EffectCard("Night Mode", "Tames peaks, lifts quiet passages and reduces deep bass.", fx.night.enabled) {
            ParameterSlider(label: "Intensity", value: fx.night.amount, range: 0...1, reset: 0.5, step: 0.05, percent: true, format: Format.percent)
        }
        EffectCard("Stereo (Mid/Side)", "Balances center and sides. Mono bass keeps low notes solid on any speaker.", fx.stereo.enabled) {
            ParameterSlider(label: "Center", value: fx.stereo.midGain, range: -12...12, step: 0.5, format: Format.db)
            ParameterSlider(label: "Sides", value: fx.stereo.sideGain, range: -12...12, step: 0.5, format: Format.db)
            ParameterSlider(label: "Mono below", value: fx.stereo.monoBass, range: 0...300, step: 10, format: { $0 < 20 ? "Off" : Format.hz($0) })
        }
        EffectCard("Limiter", "Last stage. Catches peaks 1.5 ms ahead so the output never clips.", $model.master.limiter.enabled) {
            ParameterSlider(label: "Ceiling", value: $model.master.limiter.ceiling, range: -12...0, reset: -0.3, step: 0.1, format: Format.db)
            ParameterSlider(label: "Release", value: $model.master.limiter.release, range: 10...500, reset: 80, step: 10, logarithmic: true, format: { String(format: "%.0f ms", $0) })
            ReductionMeter { $0.limiterReduction }
        }
    }
}

struct EffectCard<Content: View>: View {
    let title: String, text: String
    @Binding var enabled: Bool
    let content: Content
    init(_ title: String, _ text: String, _ enabled: Binding<Bool>, @ViewBuilder content: () -> Content) { self.title = title; self.text = text; _enabled = enabled; self.content = content() }
    var body: some View {
        Panel(title: title, trailing: { Toggle(title, isOn: $enabled).toggleStyle(LitSwitch()).controlSize(.small) }) {
            Text(text).font(.caption11).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) { content }.opacity(enabled ? 1 : 0.55)
        }
    }
}

struct LiveReadout: View {
    let label: String
    let value: @MainActor (AppModel) -> String
    init(_ l: String, _ v: @escaping @MainActor (AppModel) -> String) { label = l; value = v }
    var body: some View { HStack { Text(label).font(.label).foregroundStyle(Theme.secondary); Spacer(); LiveText(label: label) { [value] in (value($0), Ink.text) }.frame(width: 90) } }
}

struct ReductionMeter: View {
    let read: @MainActor (MeterModel) -> Float
    init(_ read: @escaping @MainActor (MeterModel) -> Float) { self.read = read }
    var body: some View {
        HStack(spacing: 10) {
            Text("Gain reduction").font(.label).foregroundStyle(Theme.secondary).frame(width: 116, alignment: .leading)
            Live(make: { m in LiveBarView(m, .trailing) { [read] in (CGFloat(read($0.meters) / 24), Ink.accent) } }).frame(height: 8)
            LiveText(label: "Gain reduction") { [read] in (String(format: "−%.1f dB", max(read($0.meters), 0)), Ink.text) }.frame(width: 72)
        }
    }
}

struct ConvolutionPanel: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Panel(title: "Convolution", trailing: { Toggle("Convolution", isOn: $model.sound.convolution.enabled).toggleStyle(LitSwitch()).controlSize(.small).disabled(model.sound.convolution.fileName == nil) }) {
            Text("Applies a WAV or AIFF impulse response, for room or headphone correction. Up to \(Int(ImpulseResponse.maximumSeconds)) seconds, mono or stereo. Adds 256 frames of latency.").font(.caption11).foregroundStyle(Theme.tertiary)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.sound.convolution.fileName ?? "No impulse response loaded").font(.label).foregroundStyle(Theme.text)
                    if let e = model.impulseError { Text(e).font(.caption11).foregroundStyle(Theme.danger) }
                    else if let i = model.impulseInfo { Text(describe(i)).font(.caption11).foregroundStyle(Theme.secondary) }
                }
                Spacer()
                Button(model.sound.convolution.fileName == nil ? "Load…" : "Replace…") { if let u = model.open([.wav, .aiff]).first { model.importImpulse(u) } }.buttonStyle(QuietButton())
                if model.sound.convolution.fileName != nil { Button("Remove") { model.sound.convolution = .init() }.buttonStyle(QuietButton()) }
            }
            if model.sound.convolution.fileName != nil {
                ParameterSlider(label: "Dry / wet", value: $model.sound.convolution.mix, range: 0...1, reset: 1, step: 0.05, percent: true, format: Format.percent)
                HStack { Toggle("Normalize level", isOn: $model.sound.convolution.normalize).toggleStyle(LitCheckbox()).font(.label); Spacer(); LiveText(label: "Audio thread load", interval: 0.5) { (String(format: "Audio thread load %.1f %%", $0.meters.stats.load * 100), Ink.secondary) }.frame(width: 180) }
            }
        }
    }
    private func describe(_ i: ImpulseResponse.Info) -> String {
        var parts = [Format.hz(i.sampleRate), i.channels == 1 ? "Mono" : "Stereo", String(format: "%.2f s", i.seconds)]
        if i.sampleRate != model.engineInfo.sampleRate { parts.append("converted to \(Format.hz(model.engineInfo.sampleRate))") }
        return parts.joined(separator: " · ")
    }
}
