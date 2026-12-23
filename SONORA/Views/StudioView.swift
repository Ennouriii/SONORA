//  StudioView.swift — the detailed window: sidebar plus one section at a time.
import SwiftUI

struct StudioView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 0) {
            Sidebar().frame(width: 204).background(Theme.sidebar)
            Rectangle().fill(Theme.stroke.opacity(0.7)).frame(width: 1)
            Group {
                switch model.section {
                case .dashboard: DashboardView()
                case .equalizer: EqualizerView()
                case .mixer: MixerView()
                case .effects: EffectsView()
                case .spatial: SpatialView()
                case .headphones: HeadphonesView()
                case .analyzer: AnalyzerView()
                case .presets: PresetsView()
                case .devices: DevicesView()
                case .plugins: PluginsView()
                case .settings: SettingsView()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(Theme.background)
        }
        .foregroundStyle(Theme.text).tint(Theme.accent).frame(minWidth: 1040, minHeight: 680).ignoresSafeArea(edges: .top)
        .alert(model.message?.title ?? "", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } }), presenting: model.message) { _ in Button("OK") {} } message: { Text($0.body) }
    }
}

private struct Sidebar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 2) {
            Text("SONORA").font(.system(size: 15, weight: .bold)).kerning(2.5).foregroundStyle(Theme.text).padding(.top, 40).padding(.bottom, 14).padding(.leading, 10)
            ForEach(AppSection.allCases) { item($0) }
            Spacer()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Circle().fill(EngineText.color(model.engineInfo.state)).frame(width: 7, height: 7)
                    Text(EngineText.title(model.engineInfo.state, bypass: model.bypass)).font(.caption11).foregroundStyle(Theme.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    Toggle("SONORA", isOn: $model.isOn).toggleStyle(.switch).controlSize(.mini).labelsHidden().tint(Theme.accent)
                }
                if let d = model.engineInfo.device, model.isOn { Label(d.name, systemImage: d.transport.symbol).font(.caption11).foregroundStyle(Theme.tertiary).lineLimit(1) }
            }.padding(10).background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
        }.padding(10)
    }
    private func item(_ s: AppSection) -> some View {
        let on = model.section == s
        return Button { model.section = s } label: {
            HStack(spacing: 9) {
                Image(systemName: s.symbol).font(.system(size: 13)).frame(width: 18).foregroundStyle(on ? Theme.accent : Theme.secondary)
                Text(s.title).font(.system(size: 13, weight: on ? .medium : .regular)).foregroundStyle(on ? Theme.text : Theme.secondary)
                Spacer(minLength: 0)
            }.padding(.horizontal, 9).padding(.vertical, 6).background(on ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension EngineText {
    static func color(_ s: SystemAudioEngine.State) -> Color {
        switch s { case .active: Theme.ok; case .listening, .starting, .recovering: Theme.accent; case .failed: Theme.danger; case .off: Theme.tertiary }
    }
}
