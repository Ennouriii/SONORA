//  EqualizerView.swift — ten faders with editable frequency, gain and Q.
import SwiftUI

struct EqualizerView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Equalizer").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text)
                Toggle("Equalizer", isOn: $model.sound.eq.enabled).toggleStyle(LitSwitch()).controlSize(.small).help("Turn the whole equalizer on or off")
                Spacer()
                PresetPicker(title: "Preset", selection: model.activePresetID) { if let id = $0 { model.applyPreset(id) } }.frame(width: 170, alignment: .trailing)
                Menu("Reset") { Button("Reset All Bands") { model.resetEqualizer() }; Button("Restore Default Frequencies") { model.restoreDefaultFrequencies() } }.menuStyle(.button).buttonStyle(QuietButton()).fixedSize()
                Button("Save as Preset…") { SavePresetPrompt.run(model) }.buttonStyle(QuietButton())
            }.padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 10)
            VStack(spacing: 12) {
                ResponseGraph(showSpectrum: model.settings.analyzer.overlayOnCurve && model.settings.analyzer.enabled).frame(minHeight: 150, idealHeight: 240).clipShape(RoundedRectangle(cornerRadius: 6))
                HStack(spacing: 14) {
                    Toggle("Link left and right", isOn: Binding(get: { model.sound.eq.linked }, set: model.setEQLinked)).toggleStyle(LitCheckbox()).font(.label)
                    if !model.sound.eq.linked {
                        Picker("Channel", selection: $model.editingChannel) { ForEach(StereoChannel.allCases) { Text($0.name).tag($0) } }.pickerStyle(.segmented).labelsHidden().frame(width: 130)
                        Button("Copy Left → Right") { model.sound.eq.copy(from: .left) }.buttonStyle(QuietButton())
                        Button("Copy Right → Left") { model.sound.eq.copy(from: .right) }.buttonStyle(QuietButton())
                    }
                    Spacer()
                    Toggle("Spectrum", isOn: $model.settings.analyzer.overlayOnCurve).toggleStyle(LitCheckbox()).font(.label)
                }
                HStack(spacing: 0) {
                    PreampStrip().frame(width: 74)
                    Rectangle().fill(Theme.stroke).frame(width: 1).padding(.vertical, 6).padding(.horizontal, 6)
                    ForEach(0..<EQBand.count, id: \.self) { BandStrip(index: $0).frame(maxWidth: .infinity) }
                }
                .padding(.vertical, 12).padding(.horizontal, 8).frame(minHeight: 300)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.stroke.opacity(0.6)))
            }.padding(.horizontal, 22).padding(.bottom, 18)
        }
    }
}

struct BandStrip: View {
    @Environment(AppModel.self) private var model
    let index: Int
    var body: some View {
        let band = model.sound.eq.bands(model.editingChannel)[index], selected = model.selectedBand == index, limit = st_max_filter_frequency(model.engineInfo.sampleRate)
        let name = "Band \(index + 1)", tooHigh = band.frequency > limit
        VStack(spacing: 7) {
            HStack(spacing: 6) {
                LampToggle(isOn: bind(\.enabled), label: "\(name) enabled")
                Button { model.resetBand(index) } label: { Image(systemName: "arrow.counterclockwise").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.tertiary).frame(width: 16, height: 16).contentShape(Rectangle()) }.buttonStyle(.plain).help("Reset this band").accessibilityLabel("Reset \(name)")
            }
            NumberField(value: band.gain, range: EQBand.gainRange, step: 0.5, width: 62, alignment: .center, label: "\(name) gain", format: { abs($0) < 0.05 ? "0.0" : String(format: "%+.1f", $0) }) { v in edit { $0.gain = v } }
            VerticalFader(value: bind(\.gain), active: band.enabled && model.sound.eq.enabled, label: "\(name) gain, \(Format.hz(band.frequency))")
            NumberField(value: band.frequency, range: EQBand.frequencyRange, step: band.frequency >= 1000 ? 100 : 1, width: 66, alignment: .center, label: "\(name) frequency", format: Format.hz) { v in edit { $0.frequency = v } }
            HStack(spacing: 3) {
                Text("Q").font(.caption11).foregroundStyle(Theme.tertiary)
                NumberField(value: band.q, range: EQBand.qRange, step: 0.1, width: 46, alignment: .center, label: "\(name) Q factor", format: Format.q) { v in edit { $0.q = v } }
            }
            if tooHigh { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Theme.accent).help("The current device runs at \(Format.hz(model.engineInfo.sampleRate)), so this band is applied at \(Format.hz(limit)).") }
        }
        .padding(.vertical, 6)
        .background(selected ? Theme.raised.opacity(0.55) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { model.selectedBand = index })
    }
    private func edit(_ change: (inout EQBand) -> Void) { model.selectedBand = index; model.updateBand(index, change) }
    private func bind<T>(_ key: WritableKeyPath<EQBand, T>) -> Binding<T> {
        Binding(get: { model.sound.eq.bands(model.editingChannel)[index][keyPath: key] }, set: { v in edit { $0[keyPath: key] = v } })
    }
}

struct PreampStrip: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        VStack(spacing: 7) {
            Text("Preamp").font(.caption11).foregroundStyle(Theme.secondary).frame(height: 17)
            NumberField(value: model.sound.eq.preamp, range: EQSettings.preampRange, step: 0.5, width: 62, alignment: .center, label: "Preamp", format: { abs($0) < 0.05 ? "0.0" : String(format: "%+.1f", $0) }) { model.sound.eq.preamp = $0 }
            VerticalFader(value: $model.sound.eq.preamp, range: EQSettings.preampRange.lowerBound...24, active: model.sound.eq.enabled, label: "Preamp")
            Button("Auto") { model.sound.eq.preamp = FrequencyResponse.suggestedPreamp(model.sound.eq, sampleRate: model.engineInfo.sampleRate) }.buttonStyle(QuietButton()).help("Lower the level just enough that boosted bands cannot clip")
            Spacer().frame(height: 18)
        }.padding(.vertical, 6)
        .onChange(of: model.sound.eq.preamp) { if model.sound.eq.preamp > EQSettings.preampRange.upperBound { model.sound.eq.preamp = EQSettings.preampRange.upperBound } }
    }
}

@MainActor enum SavePresetPrompt {
    static func run(_ model: AppModel) {
        guard let name = ask("Save as Preset", "Saves the ten EQ bands together with the effects and spatial settings that are on now. The headphone correction is not part of a preset.", model.isPresetModified ? "\(model.activePreset?.name ?? "My") edit" : "My preset", "Save") else { return }
        model.saveAsPreset(name)
    }
    static func ask(_ title: String, _ info: String, _ value: String, _ action: String) -> String? {
        let a = NSAlert(); a.messageText = title; a.informativeText = info; a.addButton(withTitle: action); a.addButton(withTitle: "Cancel")
        let f = NSTextField(string: value); f.frame = .init(x: 0, y: 0, width: 260, height: 24); a.accessoryView = f; a.window.initialFirstResponder = f
        return a.runModal() == .alertFirstButtonReturn && !f.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ? f.stringValue : nil
    }
}
