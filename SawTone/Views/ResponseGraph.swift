//  ResponseGraph.swift — what the running filters do: the total as a bold line, the headphone correction as a thin one.
import SwiftUI

enum GraphScale {
    static let span = log10(1000.0)
    static func x(_ f: Double, _ w: CGFloat) -> CGFloat { w * CGFloat(log10(max(f, 20) / 20) / span) }
    static func frequency(_ x: CGFloat, _ w: CGFloat) -> Double { 20 * pow(1000, Double(x / w)) }
    static let decades: [Double] = [20, 50, 100, 200, 500, 1000, 2000, 5000, 10_000, 20_000]
    static let minor: [Double] = [30, 40, 60, 70, 80, 90, 300, 400, 600, 700, 800, 900, 3000, 4000, 6000, 7000, 8000, 9000]
    static func name(_ f: Double) -> String { f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))" }
}

struct ResponseGraph: View {
    @Environment(AppModel.self) private var model
    var showSpectrum = false
    var interactive = true
    private static let grid = FrequencyResponse.grid(320)
    private static let limit = 24.0

    private func y(_ db: Double, _ h: CGFloat) -> CGFloat { h * CGFloat(0.5 - db / (2 * Self.limit)) }

    var body: some View {
        let eq = model.previewing?.eq ?? model.sound.eq, rate = model.engineInfo.sampleRate, channel = model.editingChannel
        let correction = model.sound.headphone.enabled ? model.selectedHeadphone.map { FrequencyResponse.correction($0, at: Self.grid, sampleRate: rate) } : nil
        let curve = total(FrequencyResponse.combined(eq, channel: channel, at: Self.grid, sampleRate: rate), correction)
        let other = eq.linked || !eq.enabled ? nil : total(FrequencyResponse.combined(eq, channel: channel == .left ? .right : .left, at: Self.grid, sampleRate: rate), correction)
        let color = !eq.enabled && correction == nil ? Theme.tertiary : eq.enabled && channel == .right && !eq.linked ? Theme.right : Theme.accent
        GeometryReader { g in
            let w = g.size.width, h = g.size.height - 16
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in drawGrid(&ctx, w, h) }
                if showSpectrum { SpectrumOverlay(settings: model.settings.analyzer).frame(height: h) }
                Canvas { ctx, _ in
                    if eq.enabled {
                        for (i, b) in eq.bands(channel).enumerated() where b.enabled && b.gain != 0 {
                            let p = path(FrequencyResponse.band(b, at: Self.grid, sampleRate: rate), w, h), selected = interactive && i == model.selectedBand
                            var area = p; area.addLine(to: .init(x: w, y: y(0, h))); area.addLine(to: .init(x: 0, y: y(0, h))); area.closeSubpath()
                            ctx.fill(area, with: .color(Theme.accent.opacity(selected ? 0.20 : 0.055)))
                            ctx.stroke(p, with: .color(Theme.accent.opacity(selected ? 0.55 : 0.18)), lineWidth: 1)
                        }
                    }
                    if let correction { ctx.stroke(path(correction, w, h), with: .color(Theme.headphones), style: .init(lineWidth: 1.2, lineJoin: .round)) }
                    if let other { ctx.stroke(path(other, w, h), with: .color(channel == .left ? Theme.right : Theme.accent), style: .init(lineWidth: 1.2, dash: [4, 3])) }
                    ctx.stroke(path(curve, w, h), with: .color(color), style: .init(lineWidth: 2.6, lineJoin: .round))
                }
                if interactive { nodes(eq.bands(channel), eq.enabled, w, h, rate) }
                if correction != nil { legend(color).frame(maxWidth: .infinity, alignment: .trailing) }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Equalizer frequency response")
    }

    /// The filters run one after the other, so their dB values add up.
    private func total(_ eq: [Double], _ correction: [Double]?) -> [Double] { correction.map { zip(eq, $0).map(+) } ?? eq }
    private func legend(_ color: Color) -> some View {
        HStack(spacing: 5) {
            Capsule().fill(color).frame(width: 14, height: 3); Text("Total")
            Capsule().fill(Theme.headphones).frame(width: 14, height: 1.5).padding(.leading, 5); Text("Headphones")
        }.font(.system(size: 9)).foregroundStyle(Theme.secondary).padding(.horizontal, 6).padding(.vertical, 3).background(Theme.well.opacity(0.8), in: RoundedRectangle(cornerRadius: 4)).padding(4).allowsHitTesting(false)
    }

    private func nodes(_ bands: [EQBand], _ on: Bool, _ w: CGFloat, _ h: CGFloat, _ rate: Double) -> some View {
        ForEach(Array(bands.enumerated()), id: \.offset) { i, b in
            let selected = i == model.selectedBand
            Button { model.selectedBand = i } label: {
                ZStack { Circle().fill(selected ? Theme.accent : Theme.panel); Circle().strokeBorder(b.enabled && on ? Theme.accent : Theme.tertiary, lineWidth: 1.5); Text("\(i + 1)").font(.system(size: 8, weight: .bold)).foregroundStyle(selected ? Theme.onAccent : Theme.text) }
                    .frame(width: 16, height: 16).padding(4).contentShape(Circle())
            }
            .buttonStyle(.plain).position(x: min(max(GraphScale.x(b.frequency, w), 9), w - 9), y: min(max(y(b.enabled ? b.gain : 0, h), 9), h - 9))
            .help("Band \(i + 1): \(Format.hz(b.frequency)), \(Format.db(b.gain)), Q \(Format.q(b.q))").accessibilityLabel("Select band \(i + 1), \(Format.hz(b.frequency))")
        }
    }
    private func path(_ v: [Double], _ w: CGFloat, _ h: CGFloat) -> Path {
        var p = Path()
        for (i, db) in v.enumerated() { let pt = CGPoint(x: w * CGFloat(i) / CGFloat(v.count - 1), y: y(min(max(db, -Self.limit - 2), Self.limit + 2), h)); i == 0 ? p.move(to: pt) : p.addLine(to: pt) }
        return p
    }
    private func drawGrid(_ ctx: inout GraphicsContext, _ w: CGFloat, _ h: CGFloat) {
        ctx.fill(Path(.init(x: 0, y: 0, width: w, height: h)), with: .color(Theme.well))
        for f in GraphScale.minor { let x = GraphScale.x(f, w); ctx.stroke(Path { $0.move(to: .init(x: x, y: 0)); $0.addLine(to: .init(x: x, y: h)) }, with: .color(Theme.stroke.opacity(0.25)), lineWidth: 1) }
        for f in GraphScale.decades {
            let x = GraphScale.x(f, w)
            ctx.stroke(Path { $0.move(to: .init(x: x, y: 0)); $0.addLine(to: .init(x: x, y: h)) }, with: .color(Theme.stroke.opacity(0.6)), lineWidth: 1)
            ctx.draw(Text(GraphScale.name(f)).font(.system(size: 9).monospacedDigit()).foregroundStyle(Theme.tertiary), at: .init(x: min(max(x, 8), w - 10), y: h + 9))
        }
        for db in stride(from: -18.0, through: 18, by: 6) {
            let yy = y(db, h)
            ctx.stroke(Path { $0.move(to: .init(x: 0, y: yy)); $0.addLine(to: .init(x: w, y: yy)) }, with: .color(db == 0 ? Theme.secondary.opacity(0.7) : Theme.stroke.opacity(0.5)), lineWidth: 1)
            if h >= 100 || db.truncatingRemainder(dividingBy: 12) == 0 { ctx.draw(Text(db > 0 ? "+\(Int(db))" : "\(Int(db))").font(.system(size: 9).monospacedDigit()).foregroundStyle(db == 0 ? Theme.secondary : Theme.tertiary), at: .init(x: 14, y: yy - 6)) }
        }
    }
}

/// Spectrum traces behind the curve.
struct SpectrumOverlay: View {
    let settings: AppSettings.Analyzer
    var body: some View {
        let style = SpectrumView.Style(settings: settings)
        Live(make: { SpectrumView($0, style) }, update: { $0.style = style }).allowsHitTesting(false).accessibilityHidden(true)
    }
}
