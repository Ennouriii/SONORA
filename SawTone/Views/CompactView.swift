//  CompactView.swift — the main window: volume, balance, ten faders and output in one place.
import SwiftUI

struct CompactView: View {
    @Environment(AppModel.self) private var model
    let openStudio: (AppSection) -> Void
    static let size = CGSize(width: 520, height: 756), minimum = CGSize(width: 520, height: 610)
    /// On a small screen there is no room for the graph. The controls, Emergency Bypass above all, come first.
    private static let graphNeeds: CGFloat = 676

    var body: some View {
        GeometryReader { g in content(showsGraph: g.size.height >= Self.graphNeeds) }.ignoresSafeArea(edges: .top)
            .background(Theme.background).foregroundStyle(Theme.text).tint(Theme.accent)
            .alert(model.message?.title ?? "", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } }), presenting: model.message) { _ in Button("OK") {} } message: { Text($0.body) }
    }

    private func content(showsGraph: Bool) -> some View {
        VStack(spacing: 0) {
            titleBar
            rule
            HStack(spacing: 0) { VolumePane().frame(maxWidth: .infinity); Rectangle().fill(Theme.well).frame(width: 1); BalancePane().frame(maxWidth: .infinity) }.frame(height: 116).background(Theme.panel)
            rule
            VStack(spacing: 10) {
                equalizerHeader
                PresetBar()
                HeadphoneBar(openStudio: openStudio)
                preamp
                // In a low window the graph gives up height first, then the faders reach their minimum.
                if showsGraph { ResponseGraph(showSpectrum: model.settings.analyzer.enabled && model.settings.analyzer.overlayOnCurve).frame(minHeight: 50, maxHeight: 118).clipShape(RoundedRectangle(cornerRadius: 5)) }
                FaderBank().layoutPriority(-1)
            }.padding(.horizontal, 14).padding(.vertical, 11).frame(maxHeight: .infinity)
            rule
            OutputBar()
        }
    }

    private var rule: some View { Rectangle().fill(Theme.well).frame(height: 1) }

    private var titleBar: some View {
        @Bindable var model = model
        return ZStack {
            Text("SawTone").font(.system(size: 13, weight: .bold)).kerning(2.2)
            HStack(spacing: 8) {
                Spacer()
                Button("Studio") { openStudio(.dashboard) }.buttonStyle(QuietButton()).help("Mixer, effects, headphones, plugins and settings")
                Toggle("SawTone", isOn: $model.isOn).toggleStyle(LitSwitch()).controlSize(.small).help(model.isOn ? "Turn SawTone off" : "Turn SawTone on")
            }.padding(.trailing, 12)
        }.frame(height: 38).background(Theme.sidebar)
    }

    private var equalizerHeader: some View {
        @Bindable var model = model
        return HStack(spacing: 10) {
            Toggle("Equalizer", isOn: $model.sound.eq.enabled).toggleStyle(LitSwitch()).controlSize(.small)
            Text("Equalizer").font(.system(size: 14, weight: .semibold))
            Spacer()
            if !model.sound.eq.linked { Picker("Channel", selection: $model.editingChannel) { ForEach(StereoChannel.allCases) { Text($0.name).tag($0) } }.pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 104) }
            Button(model.bypass ? "Original" : "Compare") { model.bypass.toggle() }.buttonStyle(QuietButton(prominent: model.bypass)).disabled(!model.isOn).help("Switch between the original and the processed sound")
            Menu {
                Toggle("Link Left and Right", isOn: Binding(get: { model.sound.eq.linked }, set: model.setEQLinked))
                if !model.sound.eq.linked { Button("Copy Left to Right") { model.sound.eq.copy(from: .left) }; Button("Copy Right to Left") { model.sound.eq.copy(from: .right) } }
                Toggle("Show Spectrum", isOn: $model.settings.analyzer.overlayOnCurve)
                Divider()
                Button("Reset All Bands") { model.resetEqualizer() }
                Button("Restore Default Frequencies") { model.restoreDefaultFrequencies() }
                Divider()
                Button("Open Large Equalizer") { openStudio(.equalizer) }; Button("Settings…") { openStudio(.settings) }
            } label: { Image(systemName: "gearshape").font(.system(size: 13)) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().foregroundStyle(Theme.secondary).accessibilityLabel("Equalizer options")
        }
    }

    private var preamp: some View {
        @Bindable var model = model
        return HStack(spacing: 10) {
            Text("Global").font(.label).foregroundStyle(Theme.secondary)
            HorizontalSlider(value: $model.sound.eq.preamp, range: EQSettings.preampRange, reset: 0, label: "Global gain", format: Format.db)
            NumberField(value: model.sound.eq.preamp, range: EQSettings.preampRange, step: 0.5, width: 62, label: "Global gain", format: Format.db) { model.sound.eq.preamp = $0 }
            Button("Auto") { model.sound.eq.preamp = FrequencyResponse.suggestedPreamp(model.sound.eq, sampleRate: model.engineInfo.sampleRate) }.buttonStyle(QuietButton()).help("Lower the level just enough that boosted bands cannot clip")
        }
    }
}

private struct VolumePane: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let g = model.master.gain, percent = VolumeKnob.gainToPercent(min(g, 0)), boost = max(g, 0)
        VStack(spacing: 5) {
            Text("Volume").font(.label).foregroundStyle(Theme.secondary)
            HStack(spacing: 12) {
                VStack(spacing: 5) {
                    Text("Level").font(.caption11).foregroundStyle(Theme.tertiary)
                    NumberField(value: percent, range: 0...1, step: 0.02, percent: true, width: 54, alignment: .center, label: "Volume", format: Format.percent) { model.setOutputGain(VolumeKnob.percentToGain($0)) }
                }
                Knob(position: Binding(get: { VolumeKnob.position(gain: g) }, set: { model.setOutputGain(VolumeKnob.gain(position: $0)) }), reset: VolumeKnob.unity, detent: VolumeKnob.unity, label: "Volume and boost", valueText: Format.gainOrOff(g, floor: MasterSettings.floor), active: !model.master.muted)
                VStack(spacing: 5) {
                    Text("Boost").font(.caption11).foregroundStyle(Theme.tertiary)
                    NumberField(value: boost, range: 0...VolumeKnob.maximumBoost, step: 0.5, width: 54, alignment: .center, label: "Boost", format: Format.db) { model.setOutputGain($0) }
                }
            }
            Button { model.master.muted.toggle() } label: { Label(model.master.muted ? "Muted" : "Mute", systemImage: model.master.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.caption11) }.buttonStyle(.plain).foregroundStyle(model.master.muted ? Theme.accent : Theme.tertiary)
        }
    }
}

private struct BalancePane: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        let b = model.sound.channels.balance
        VStack(spacing: 5) {
            Text("Balance").font(.label).foregroundStyle(Theme.secondary)
            HStack(spacing: 12) {
                side("Left", min(1, 1 - b)) { model.sound.channels.balance = 1 - $0 }
                Knob(position: Binding(get: { (b + 1) / 2 }, set: { model.sound.channels.balance = (($0 * 2 - 1) * 100).rounded() / 100 }), origin: 0.5, reset: 0.5, detent: 0.5, label: "Balance", valueText: ChannelPanel.balance(b))
                side("Right", min(1, 1 + b)) { model.sound.channels.balance = $0 - 1 }
            }
            Toggle("Mono", isOn: $model.sound.channels.mono).toggleStyle(LitCheckbox()).controlSize(.mini).font(.caption11).foregroundStyle(Theme.tertiary)
        }
    }
    private func side(_ name: String, _ v: Double, _ set: @escaping (Double) -> Void) -> some View {
        VStack(spacing: 5) { Text(name).font(.caption11).foregroundStyle(Theme.tertiary); NumberField(value: v, range: 0...1, step: 0.05, percent: true, width: 54, alignment: .center, label: "\(name) level", format: Format.percent, commit: set) }
    }
}

private struct PresetBar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 8) {
            Button { if let p = model.activePreset { model.deletePreset(p.id) } } label: { Image(systemName: "minus").frame(width: 12, height: 14) }.buttonStyle(QuietButton()).disabled(model.activePreset?.isFactory ?? true).help("Delete this preset").accessibilityLabel("Delete preset")
            Menu {
                let mine = model.presets.filter { !$0.isFactory }
                if !mine.isEmpty { Section("My presets") { ForEach(mine) { p in Button(p.name) { model.applyPreset(p.id) } } } }
                Section("Factory presets") { ForEach(model.presets.filter(\.isFactory)) { p in Button(p.name) { model.applyPreset(p.id) } } }
            } label: { Text(model.activeProfileDescription).font(.system(size: 13)).frame(maxWidth: .infinity) }
                .menuStyle(.button).buttonStyle(WellButton()).accessibilityLabel("Preset: \(model.activeProfileDescription)")
            Button { SavePresetPrompt.run(model) } label: { Image(systemName: "plus").frame(width: 12, height: 14) }.buttonStyle(QuietButton()).help("Save the current sound as a preset").accessibilityLabel("Save preset")
        }
    }
}

/// Headphone correction: on or off, which model, and importing one that is not in the list.
private struct HeadphoneBar: View {
    @Environment(AppModel.self) private var model
    let openStudio: (AppSection) -> Void
    @State private var choosing = false
    var body: some View {
        let chosen = model.selectedHeadphone, on = model.sound.headphone.enabled && chosen != nil
        HStack(spacing: 8) {
            Toggle("Headphone correction", isOn: Binding(get: { on }, set: { if chosen == nil { choosing = true } else { model.sound.headphone.enabled = $0 } }))
                .toggleStyle(LitSwitch()).controlSize(.small).help(on ? "Turn headphone correction off" : "Turn headphone correction on")
            Button { choosing.toggle() } label: {
                Label(chosen?.name ?? "Choose your headphones", systemImage: "headphones").font(.system(size: 13)).foregroundStyle(on ? Theme.accent : Theme.secondary)
            }
            .buttonStyle(WellButton()).help("Corrects the sound of your headphones. Runs after the equalizer, so your EQ stays as it is.")
            .accessibilityLabel("Headphone model: \(chosen?.name ?? "none")")
            .popover(isPresented: $choosing, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    HeadphoneList { choosing = false }.frame(height: 320)
                    Button("Show Curve and Filters…") { choosing = false; openStudio(.headphones) }.buttonStyle(QuietButton())
                }.padding(12).frame(width: 300).background(Theme.panel).foregroundStyle(Theme.text).tint(Theme.accent)
            }
            Button { model.chooseHeadphoneFiles() } label: { Image(systemName: "square.and.arrow.down").frame(width: 12, height: 14) }.buttonStyle(QuietButton()).help("Import an AutoEQ ParametricEQ.txt file").accessibilityLabel("Import AutoEQ profile")
        }
    }
}

struct WellButton: ButtonStyle {
    func makeBody(configuration c: ButtonStyleConfiguration) -> some View {
        HStack { Spacer(minLength: 0); c.label.foregroundStyle(Theme.accent).lineLimit(1); Spacer(minLength: 0); Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.accent) }
            .padding(.horizontal, 10).padding(.vertical, 6).background(Theme.well, in: RoundedRectangle(cornerRadius: 5)).overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.stroke)).contentShape(Rectangle())
    }
}

/// Ten faders: frequency above, gain and Q below, every number editable.
private struct FaderBank: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Hz").frame(height: 20); Spacer(); Text("Gain").frame(height: 20); Text("Q").frame(height: 20).padding(.top, 4); Text("On").frame(height: 17).padding(.top, 3)
            }.font(.caption11).foregroundStyle(Theme.tertiary).frame(width: 28, alignment: .leading)
            ForEach(0..<EQBand.count, id: \.self) { FaderColumn(index: $0).frame(maxWidth: .infinity) }
        }.frame(minHeight: 200, maxHeight: .infinity)
    }
}

private struct FaderColumn: View {
    @Environment(AppModel.self) private var model
    let index: Int
    var body: some View {
        let band = model.sound.eq.bands(model.editingChannel)[index], name = "Band \(index + 1)", selected = model.selectedBand == index
        VStack(spacing: 0) {
            NumberField(value: band.frequency, range: EQBand.frequencyRange, step: band.frequency >= 1000 ? 100 : 1, width: 42, alignment: .center, compact: true, label: "\(name) frequency", format: Format.shortHz) { v in edit { $0.frequency = v } }.frame(height: 20)
            VerticalFader(value: bind(\.gain), active: band.enabled && model.sound.eq.enabled, capWidth: 26, label: "\(name) gain, \(Format.hz(band.frequency))").background(selected ? Theme.raised.opacity(0.5) : .clear, in: RoundedRectangle(cornerRadius: 4))
            NumberField(value: band.gain, range: EQBand.gainRange, step: 0.5, width: 42, alignment: .center, compact: true, label: "\(name) gain", format: Format.signed) { v in edit { $0.gain = v } }.frame(height: 20)
            NumberField(value: band.q, range: EQBand.qRange, step: 0.1, width: 42, alignment: .center, compact: true, label: "\(name) Q factor", format: Format.q) { v in edit { $0.q = v } }.frame(height: 20).padding(.top, 4)
            LampToggle(isOn: bind(\.enabled), label: "\(name) enabled").padding(.top, 3)
        }
        .contextMenu { Button("Reset Band") { model.resetBand(index) }; Button(band.enabled ? "Turn Band Off" : "Turn Band On") { edit { $0.enabled.toggle() } } }
        .simultaneousGesture(TapGesture().onEnded { model.selectedBand = index })
    }
    private func edit(_ change: (inout EQBand) -> Void) { model.selectedBand = index; model.updateBand(index, change) }
    private func bind<T>(_ key: WritableKeyPath<EQBand, T>) -> Binding<T> { Binding(get: { model.sound.eq.bands(model.editingChannel)[index][keyPath: key] }, set: { v in edit { $0[keyPath: key] = v } }) }
}

private struct OutputBar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let i = model.engineInfo, pinned = model.devices.first { $0.uid == model.settings.outputUID }
        VStack(spacing: 7) {
            HStack(spacing: 12) {
                VStack(spacing: 3) { LevelMeter(.output, 0); LevelMeter(.output, 1) }.frame(maxWidth: .infinity)
                Menu {
                    Button("Follow macOS Output") { model.settings.outputUID = nil }
                    Divider()
                    ForEach(model.devices) { d in Button(d.name) { model.settings.outputUID = d.uid } }
                } label: { Label(pinned?.name ?? i.device?.name ?? model.systemDefaultDevice?.name ?? "No output", systemImage: (pinned ?? i.device)?.transport.symbol ?? "hifispeaker").font(.system(size: 13)) }
                    .menuStyle(.button).buttonStyle(WellButton()).frame(width: 236).accessibilityLabel("Output device")
            }
            HStack(spacing: 6) {
                Circle().fill(EngineText.color(i.shown)).frame(width: 6, height: 6)
                Text(i.permissionSuspect ? "macOS is not passing audio to SawTone." : EngineText.title(i.shown, bypass: model.bypass) + " · " + EngineText.detail(i, device: false)).font(.caption11).foregroundStyle(i.permissionSuspect ? Theme.accent : Theme.tertiary).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 6)
                if i.permissionSuspect { Button("Allow…") { PermissionNote.openSettings() }.buttonStyle(QuietButton(prominent: true)) }
                else { Button("Emergency Bypass") { model.emergencyBypass() }.buttonStyle(.plain).font(.caption11).foregroundStyle(model.isOn ? Theme.danger : Theme.tertiary).disabled(!model.isOn).help("Disconnect SawTone immediately and let macOS play audio directly") }
            }.frame(height: 24)
        }.padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 7).background(Theme.panel)
    }
}
