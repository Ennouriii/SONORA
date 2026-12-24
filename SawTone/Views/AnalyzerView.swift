//  AnalyzerView.swift — full-size spectrum, left and right separately.
import SwiftUI

struct AnalyzerView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        let a = $model.settings.analyzer
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Audio Analyzer").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text)
                Toggle("Analyzer", isOn: a.enabled).toggleStyle(LitSwitch()).controlSize(.small)
                Spacer()
                legend(Theme.accent, "Left"); legend(Theme.right, "Right"); Text("Dashed: before processing").font(.caption11).foregroundStyle(Theme.tertiary)
            }.padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 10)
            VStack(spacing: 12) {
                SpectrumPlot().frame(minHeight: 220).clipShape(RoundedRectangle(cornerRadius: 6)).overlay { if let notice { Text(notice).font(.label).foregroundStyle(Theme.secondary) } }
                HStack(alignment: .top, spacing: 14) {
                    Panel("Display") {
                        HStack { Toggle("After processing", isOn: a.showPost); Toggle("Before processing", isOn: a.showPre); Toggle("Peak hold", isOn: a.peakHold) }.toggleStyle(LitCheckbox()).font(.label)
                        ParameterSlider(label: "Smoothing", value: a.smoothing, range: 0...1, reset: 0.6, step: 0.05, percent: true, labelWidth: 80, format: Format.percent)
                        HStack {
                            Text("FFT size").font(.label).foregroundStyle(Theme.secondary)
                            Picker("FFT size", selection: a.fftSize) { ForEach(AppSettings.Analyzer.fftSizes, id: \.self) { Text(String($0)).tag($0) } }.labelsHidden().controlSize(.small).frame(width: 90)
                            Text("Refresh").font(.label).foregroundStyle(Theme.secondary)
                            Picker("Refresh", selection: a.refreshRate) { ForEach(AppSettings.Analyzer.refreshRates, id: \.self) { Text("\($0) fps").tag($0) } }.labelsHidden().controlSize(.small).frame(width: 84)
                            Spacer()
                            Text(String(format: "%.1f Hz per bin", model.engineInfo.sampleRate / Double(model.settings.analyzer.fftSize))).font(.readout).foregroundStyle(Theme.tertiary)
                        }
                    }
                    Panel("Levels") {
                        Text("Before").font(.caption11).foregroundStyle(Theme.tertiary); LevelMeter(.input, 0); LevelMeter(.input, 1)
                        Text("After").font(.caption11).foregroundStyle(Theme.tertiary); LevelMeter(.output, 0); LevelMeter(.output, 1)
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 22).padding(.bottom, 18)
        }
    }
    private var notice: String? { !model.settings.analyzer.enabled ? "The analyzer is off" : !model.isOn ? "Turn SawTone on to see the live spectrum" : !model.engineInfo.state.isRunning ? "Waiting for the audio engine" : nil }
    private func legend(_ c: Color, _ t: String) -> some View { HStack(spacing: 5) { RoundedRectangle(cornerRadius: 1).fill(c).frame(width: 14, height: 3); Text(t).font(.caption11).foregroundStyle(Theme.secondary) } }
}

struct SpectrumPlot: View {
    @Environment(AppModel.self) private var model
    private static let bottom: Float = -96
    var body: some View {
        let style = SpectrumView.Style(settings: model.settings.analyzer, separate: true, bottom: Self.bottom)
        ZStack(alignment: .top) {
            Canvas { ctx, size in grid(&ctx, size.width, size.height - 16) }
            Live(make: { SpectrumView($0, style) }, update: { $0.style = style }).padding(.bottom, 16)
        }.accessibilityElement().accessibilityLabel("Live spectrum")
    }
    private func grid(_ ctx: inout GraphicsContext, _ w: CGFloat, _ h: CGFloat) {
        ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)), with: .color(Theme.well))
        for f in GraphScale.decades {
            let x = GraphScale.x(f, w)
            ctx.stroke(Path { $0.move(to: .init(x: x, y: 0)); $0.addLine(to: .init(x: x, y: h)) }, with: .color(Theme.stroke.opacity(0.6)), lineWidth: 1)
            ctx.draw(Text(GraphScale.name(f)).font(.system(size: 9).monospacedDigit()).foregroundStyle(Theme.tertiary), at: .init(x: min(max(x, 8), w - 10), y: h + 9))
        }
        for db in stride(from: -12, through: -84, by: -12) {
            let y = h * CGFloat(Float(db) / Self.bottom)
            ctx.stroke(Path { $0.move(to: .init(x: 0, y: y)); $0.addLine(to: .init(x: w, y: y)) }, with: .color(Theme.stroke.opacity(0.5)), lineWidth: 1)
            ctx.draw(Text("\(db)").font(.system(size: 9).monospacedDigit()).foregroundStyle(Theme.tertiary), at: .init(x: 14, y: y - 6))
        }
    }
}
