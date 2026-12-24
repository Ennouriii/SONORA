//  PresetsView.swift
import SwiftUI

struct PresetsView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Page(title: "Presets", actions: {
            Button("Import…") { model.importPresets() }.buttonStyle(QuietButton())
            Menu("Export") { if let p = model.activePreset { Button("Export “\(p.name)”…") { model.exportPresets([p]) } }; Button("Export My Presets…") { model.exportPresets(model.presets.filter { !$0.isFactory }) }.disabled(model.presets.allSatisfy(\.isFactory)); Button("Export All…") { model.exportPresets(model.presets) } }.menuStyle(.button).buttonStyle(QuietButton()).fixedSize()
            Button("Restore Factory Presets") { model.restoreFactoryPresets() }.buttonStyle(QuietButton()).help("Undoes changes to the 18 factory presets. Your own presets stay.")
            Button("Save Current Sound…") { SavePresetPrompt.run(model) }.buttonStyle(QuietButton(prominent: true))
        }) {
            let mine = model.presets.filter { !$0.isFactory }
            if !mine.isEmpty { Text("My presets").font(.panelTitle).foregroundStyle(Theme.text); grid(mine) }
            Text("Factory presets").font(.panelTitle).foregroundStyle(Theme.text); grid(model.presets.filter(\.isFactory))
        }.onDisappear { model.preview(nil) }
    }
    private func grid(_ list: [Preset]) -> some View { LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], spacing: 12) { ForEach(list) { PresetCard(preset: $0) } } }
}

private struct PresetCard: View {
    @Environment(AppModel.self) private var model
    let preset: Preset
    var body: some View {
        let active = model.activePresetID == preset.id, previewing = model.previewing?.id == preset.id
        VStack(alignment: .leading, spacing: 8) {
            CurveThumbnail(eq: preset.eq, active: active).frame(height: 54)
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(preset.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(status(active, previewing)).font(.caption11).foregroundStyle(previewing || active ? Theme.accent : Theme.tertiary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Button { model.preview(previewing ? nil : preset) } label: { Image(systemName: previewing ? "stop.fill" : "ear").font(.system(size: 11)).frame(width: 22, height: 22).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(previewing ? Theme.accent : Theme.secondary).help(previewing ? "Stop preview" : "Preview without applying").accessibilityLabel(previewing ? "Stop preview" : "Preview \(preset.name)")
                actions
            }
        }
        .padding(10).background(Theme.panel, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(active ? Theme.accent : Theme.stroke.opacity(0.6), lineWidth: active ? 1.5 : 1))
        .contentShape(Rectangle()).onTapGesture { model.applyPreset(preset.id) }
        .accessibilityElement(children: .contain).accessibilityAction(named: "Apply") { model.applyPreset(preset.id) }
    }
    private var actions: some View {
        Menu {
            Button("Update with Current Sound") { model.overwritePreset(preset.id) }
            Button("Duplicate") { model.duplicatePreset(preset.id) }
            Button("Rename…") { if let n = SavePresetPrompt.ask("Rename Preset", "", preset.name, "Rename") { model.renamePreset(preset.id, to: n) } }
            Button("Export…") { model.exportPresets([preset]) }
            Button("Use at Launch") { model.settings.defaultPresetID = preset.id }
            if !preset.isFactory { Divider(); Button("Delete", role: .destructive) { model.deletePreset(preset.id) } }
        } label: { Image(systemName: "ellipsis").frame(width: 22, height: 22) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().foregroundStyle(Theme.secondary).accessibilityLabel("More actions for \(preset.name)")
    }
    private func status(_ active: Bool, _ previewing: Bool) -> String {
        if previewing { return "Previewing" }
        if active { return model.isPresetModified ? "Active, edited" : "Active" }
        let n = preset.effects?.activeNames ?? []
        return n.isEmpty ? (preset.spatial?.enabled == true ? "EQ, Spatial" : "EQ") : "EQ, " + n.joined(separator: ", ")
    }
}

struct CurveThumbnail: View {
    let eq: EQSettings
    var active = false
    private static let grid = FrequencyResponse.grid(80)
    var body: some View {
        Canvas { ctx, s in
            let r = FrequencyResponse.combined(eq, at: Self.grid, sampleRate: 48000, includePreamp: false), c = active ? Theme.accent : Theme.secondary
            func y(_ d: Double) -> CGFloat { s.height * CGFloat(0.5 - d / 26) }
            ctx.stroke(Path { $0.move(to: .init(x: 0, y: y(0))); $0.addLine(to: .init(x: s.width, y: y(0))) }, with: .color(Theme.stroke), lineWidth: 1)
            var p = Path()
            for (i, d) in r.enumerated() { let pt = CGPoint(x: s.width * CGFloat(i) / CGFloat(r.count - 1), y: y(d)); if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) } }
            var a = p; a.addLine(to: .init(x: s.width, y: y(0))); a.addLine(to: .init(x: 0, y: y(0))); a.closeSubpath()
            ctx.fill(a, with: .color(c.opacity(0.14))); ctx.stroke(p, with: .color(c), lineWidth: 1.5)
        }.background(Theme.well, in: RoundedRectangle(cornerRadius: 4)).accessibilityHidden(true)
    }
}
