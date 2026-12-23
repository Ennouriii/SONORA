//  SpatialView.swift
import SwiftUI

struct SpatialView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        let s = $model.sound.spatial
        Page(title: "Spatial Audio", actions: { Toggle("Spatial Audio", isOn: s.enabled).toggleStyle(.switch).controlSize(.small).labelsHidden().tint(Theme.accent) }) {
            HStack(alignment: .top, spacing: 14) {
                Panel("Stage") {
                    HStack { Text("Listening on").font(.label).foregroundStyle(Theme.secondary); Spacer(); Picker("Listening on", selection: s.listening) { Text("Headphones").tag(SpatialSettings.Listening.headphones); Text("Speakers").tag(SpatialSettings.Listening.speakers) }.pickerStyle(.segmented).labelsHidden().frame(width: 200) }
                    ParameterSlider(label: "Stereo width", value: s.width, range: 0...2, reset: 1, step: 0.05, percent: true, format: Format.percent)
                    ParameterSlider(label: "Crossfeed", value: s.crossfeed, range: 0...1, step: 0.05, percent: true, format: Format.percent).disabled(model.sound.spatial.listening == .speakers)
                    ParameterSlider(label: "Virtual surround", value: s.surround, range: 0...1, step: 0.05, percent: true, format: Format.percent)
                    ParameterSlider(label: "Ambience", value: s.ambience, range: 0...1, step: 0.05, percent: true, format: Format.percent).disabled(model.settings.lowCPU)
                    Text(model.sound.spatial.listening == .headphones ? "Crossfeed lets each ear hear a little of the opposite channel, as with speakers." : "Speaker mode uses crosstalk cancellation. It works best when you sit centered in front of the speakers.").font(.caption11).foregroundStyle(Theme.tertiary)
                    Text("Virtual surround is a software simulation for stereo sources. It is not Dolby Atmos or Apple Spatial Audio, and does not decode surround formats.").font(.caption11).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
                }
                Panel("Stereo field") { StereoField(); CorrelationBar(value: model.meters.correlation) }.frame(width: 300)
            }
            ChannelPanel()
        }.live(spectrum: true)
    }
}

/// Goniometer of the actual output: mono is a vertical line, wide stereo spreads sideways.
struct StereoField: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        TimelineView(.animation(minimumInterval: model.settings.lowCPU ? 0.1 : 1 / 30)) { t in
            Canvas { ctx, size in _ = t.date; draw(&ctx, size) }
        }.frame(height: 210).accessibilityLabel("Stereo field display")
    }
    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let r = min(size.width, size.height) / 2 - 4, c = CGPoint(x: size.width / 2, y: size.height / 2), d = r * 0.7071
        ctx.fill(Path(ellipseIn: .init(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(Theme.well))
        var axes = Path()
        axes.move(to: .init(x: c.x, y: c.y - r)); axes.addLine(to: .init(x: c.x, y: c.y + r))
        axes.move(to: .init(x: c.x - r, y: c.y)); axes.addLine(to: .init(x: c.x + r, y: c.y))
        axes.move(to: .init(x: c.x - d, y: c.y - d)); axes.addLine(to: .init(x: c.x + d, y: c.y + d))
        axes.move(to: .init(x: c.x + d, y: c.y - d)); axes.addLine(to: .init(x: c.x - d, y: c.y + d))
        ctx.stroke(axes, with: .color(Theme.stroke), lineWidth: 1)
        ctx.draw(Text("L").font(.readout).foregroundStyle(Theme.tertiary), at: .init(x: c.x - d - 8, y: c.y - d - 8))
        ctx.draw(Text("R").font(.readout).foregroundStyle(Theme.tertiary), at: .init(x: c.x + d + 8, y: c.y - d - 8))
        let n = 1024
        var l = [Float](repeating: 0, count: n), right = l
        guard model.engineInfo.state == .active, sn_kernel_copy_analyzer(model.engine.kernel, true, &l, &right, Int32(n)) else { return }
        var dots = Path()
        for i in stride(from: 0, to: n, by: 2) {
            let side = CGFloat(right[i] - l[i]) * 0.7071, mid = CGFloat(l[i] + right[i]) * 0.7071, m = max(1, (side * side + mid * mid).squareRoot())
            dots.addEllipse(in: .init(x: c.x + side / m * r - 0.8, y: c.y - mid / m * r - 0.8, width: 1.6, height: 1.6))
        }
        ctx.fill(dots, with: .color(Theme.accent.opacity(0.75)))
    }
}

struct CorrelationBar: View {
    let value: Float
    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { g in ZStack(alignment: .leading) { Capsule().fill(Theme.well); Capsule().fill(value < 0 ? Theme.danger : Theme.ok).frame(width: 8).offset(x: (g.size.width - 8) * CGFloat((value + 1) / 2)) } }.frame(height: 8)
            HStack { Text("Out of phase"); Spacer(); Text("Wide"); Spacer(); Text("Mono") }.font(.caption11).foregroundStyle(Theme.tertiary)
        }.accessibilityElement().accessibilityLabel("Phase correlation").accessibilityValue(String(format: "%.2f", value))
    }
}
