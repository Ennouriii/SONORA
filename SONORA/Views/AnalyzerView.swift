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
                        Text("Before").font(.caption11).foregroundStyle(Theme.tertiary); LevelMeter(channel: model.meters.input[0], label: "L"); LevelMeter(channel: model.meters.input[1], label: "R")
                        Text("After").font(.caption11).foregroundStyle(Theme.tertiary); LevelMeter(channel: model.meters.output[0], label: "L"); LevelMeter(channel: model.meters.output[1], label: "R")
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 22).padding(.bottom, 18)
        }.live(spectrum: true)
    }
    private var notice: String? { !model.settings.analyzer.enabled ? "The analyzer is off" : !model.isOn ? "Turn SONORA on to see the live spectrum" : !model.engineInfo.state.isRunning ? "Waiting for the audio engine" : nil }
    private func legend(_ c: Color, _ t: String) -> some View { HStack(spacing: 5) { RoundedRectangle(cornerRadius: 1).fill(c).frame(width: 14, height: 3); Text(t).font(.caption11).foregroundStyle(Theme.secondary) } }
}

struct SpectrumPlot: View {
    @Environment(AppModel.self) private var model
    private static let bottom: Float = -96
    var body: some View {
        let s = model.settings.analyzer, pre = model.analyzer.pre, post = model.analyzer.post
        Canvas { ctx, size in
            let w = size.width, h = size.height - 16
            grid(&ctx, w, h)
            if s.showPre { line(&ctx, pre.left, Theme.accent.opacity(0.7), 1, w, h, dashed: true); line(&ctx, pre.right, Theme.right.opacity(0.7), 1, w, h, dashed: true) }
            if s.showPost {
                area(&ctx, post.left, Theme.accent.opacity(0.14), w, h); area(&ctx, post.right, Theme.right.opacity(0.14), w, h)
                if s.peakHold { line(&ctx, post.peakLeft, Theme.accent.opacity(0.4), 1, w, h); line(&ctx, post.peakRight, Theme.right.opacity(0.4), 1, w, h) }
                line(&ctx, post.left, Theme.accent, 1.5, w, h); line(&ctx, post.right, Theme.right, 1.5, w, h)
            }
        }.accessibilityLabel("Live spectrum")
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
    private func line(_ ctx: inout GraphicsContext, _ v: [Float], _ c: Color, _ width: CGFloat, _ w: CGFloat, _ h: CGFloat, dashed: Bool = false) {
        guard v.count > 1 else { return }
        ctx.stroke(SpectrumLayer.path(v, w, h, 0, Self.bottom), with: .color(c), style: StrokeStyle(lineWidth: width, lineJoin: .round, dash: dashed ? [3, 3] : []))
    }
    private func area(_ ctx: inout GraphicsContext, _ v: [Float], _ c: Color, _ w: CGFloat, _ h: CGFloat) {
        guard v.count > 1 else { return }
        var p = SpectrumLayer.path(v, w, h, 0, Self.bottom)
        p.addLine(to: .init(x: w, y: h)); p.addLine(to: .init(x: 0, y: h)); p.closeSubpath(); ctx.fill(p, with: .color(c))
    }
}
