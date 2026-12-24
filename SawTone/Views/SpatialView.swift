//  SpatialView.swift
import SwiftUI

struct SpatialView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        let s = $model.sound.spatial
        Page(title: "Spatial Audio", actions: { Toggle("Spatial Audio", isOn: s.enabled).toggleStyle(LitSwitch()).controlSize(.small) }) {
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
                Panel("Stereo field") { StereoField(); CorrelationBar() }.frame(width: 300)
            }
            ChannelPanel()
        }
    }
}

/// Goniometer of the actual output: mono is a vertical line, wide stereo spreads sideways.
struct StereoField: View {
    static func radius(_ size: CGSize) -> CGFloat { min(size.width, size.height) / 2 - 4 }
    var body: some View {
        ZStack { Canvas { ctx, size in drawScale(&ctx, size) }; Live(make: { StereoDotsView($0) }) }
            .frame(height: 210).accessibilityElement().accessibilityLabel("Stereo field display")
    }
    private func drawScale(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let r = Self.radius(size), c = CGPoint(x: size.width / 2, y: size.height / 2), d = r * 0.7071
        ctx.fill(Path(ellipseIn: .init(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(Theme.well))
        var axes = Path()
        axes.move(to: .init(x: c.x, y: c.y - r)); axes.addLine(to: .init(x: c.x, y: c.y + r))
        axes.move(to: .init(x: c.x - r, y: c.y)); axes.addLine(to: .init(x: c.x + r, y: c.y))
        axes.move(to: .init(x: c.x - d, y: c.y - d)); axes.addLine(to: .init(x: c.x + d, y: c.y + d))
        axes.move(to: .init(x: c.x + d, y: c.y - d)); axes.addLine(to: .init(x: c.x - d, y: c.y + d))
        ctx.stroke(axes, with: .color(Theme.stroke), lineWidth: 1)
        ctx.draw(Text("L").font(.readout).foregroundStyle(Theme.tertiary), at: .init(x: c.x - d - 8, y: c.y - d - 8))
        ctx.draw(Text("R").font(.readout).foregroundStyle(Theme.tertiary), at: .init(x: c.x + d + 8, y: c.y - d - 8))
    }
}

struct CorrelationBar: View {
    var body: some View {
        VStack(spacing: 4) {
            Live(make: { m in
                let v = LiveBarView(m, .marker(8)) { let c = $0.meters.correlation; return (CGFloat((c + 1) / 2), c < 0 ? Ink.danger : Ink.ok) }
                v.spoken = { [weak m] in ("Phase correlation", String(format: "%.2f", m?.meters.correlation ?? 1)) }
                return v
            }).frame(height: 8)
            HStack { Text("Out of phase"); Spacer(); Text("Wide"); Spacer(); Text("Mono") }.font(.caption11).foregroundStyle(Theme.tertiary)
        }
    }
}
