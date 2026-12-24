//  LiveViews.swift — meters, traces and fast-changing numbers, drawn with Core Animation outside SwiftUI.
//
//  A SwiftUI view that changes 30 times a second makes its window lay out every button, text and slider 30 times a
//  second. The views in this file change only their own layers, and SwiftUI sees them as a rectangle of fixed size.
//  They work only while someone can see them: in a closed, minimized or completely covered window they detach, and
//  when the last one has detached, the meter timer and the FFT stop too.
import AppKit
import SwiftUI

class LiveView: NSView {
    struct Needs: OptionSet {
        let rawValue: Int
        static let meters = Needs(rawValue: 1), spectrum = Needs(rawValue: 2), samples = Needs(rawValue: 4)
    }
    let model: AppModel
    let needs: Needs
    private(set) var isLive = false
    var spoken: (@MainActor () -> (label: String, value: String))?
    private var token: NSObjectProtocol?
    private var arrangedSize = CGSize(width: -1, height: -1)

    init(_ model: AppModel, _ needs: Needs) {
        self.model = model; self.needs = needs
        super.init(frame: .zero)
        wantsLayer = true; layerContentsRedrawPolicy = .never
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: For subclasses

    /// Lays out and colours the layers. Called when the size, the screen or the appearance changes.
    func arrange() {}
    /// Shows the newest values. Called for every update while the view is on screen.
    func refresh() {}
    func livenessChanged() {}

    func color(_ c: NSColor, _ alpha: CGFloat = 1) -> CGColor {
        var out = c.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { out = c.cgColor }
        return alpha == 1 ? out : out.copy(alpha: alpha) ?? out
    }
    /// Adds a layer that changes at once instead of animating.
    func add<L: CALayer>(_ l: L) -> L {
        l.actions = Dictionary(uniqueKeysWithValues: ["contents", "contentsRect", "bounds", "position", "path", "hidden", "opacity", "string", "backgroundColor", "foregroundColor", "strokeColor", "fillColor", "sublayers"].map { ($0, NSNull()) })
        layer?.addSublayer(l)
        return l
    }
    var pixels: CGFloat { window?.backingScaleFactor ?? 2 }

    // MARK: Visibility

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }      // clicks belong to the SwiftUI view around it

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let token { NotificationCenter.default.removeObserver(token) }
        token = window.map { w in
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.updateLiveness() } }
        }
        rearrange(); updateLiveness()
    }
    override func viewDidHide() { super.viewDidHide(); updateLiveness() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateLiveness() }

    private func updateLiveness() {
        let now = window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false && !isHiddenOrHasHiddenAncestor
        guard now != isLive else { return }
        isLive = now
        if needs.contains(.meters) { now ? model.meters.attach(self) : model.meters.detach(self) }
        if needs.contains(.spectrum) { now ? model.analyzer.attach(self) : model.analyzer.detach(self) }
        if needs.contains(.samples) { model.analyzer.useSamples(now) }
        livenessChanged()
    }

    // MARK: Layout

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); if s != arrangedSize { rearrange() } }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); rearrange() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); rearrange() }
    func rearrange() {
        arrangedSize = frame.size
        guard bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true); arrange(); refresh(); CATransaction.commit()
    }
    static func refresh(_ views: [LiveView]) {
        guard !views.isEmpty else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true); for v in views { v.refresh() }; CATransaction.commit()
    }

    // MARK: Accessibility. Values are read when asked for.

    override func isAccessibilityElement() -> Bool { spoken != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { spoken?().label }
    override func accessibilityValue() -> Any? { spoken?().value }
}

/// Places a live view in SwiftUI. It takes whatever size it is offered, so its content can never cause a layout.
struct Live<V: LiveView>: NSViewRepresentable {
    @Environment(AppModel.self) private var model
    let make: @MainActor (AppModel) -> V
    var update: @MainActor (V) -> Void = { _ in }
    func makeNSView(context: Context) -> V { let v = make(model); update(v); return v }
    func updateNSView(_ v: V, context: Context) { update(v) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: V, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions() }
}

// MARK: - Numbers

/// One line of text that changes often.
final class LiveTextView: LiveView {
    typealias Reading = (text: String, color: NSColor)
    private let read: @MainActor (AppModel) -> Reading
    private let font: NSFont, interval: Double
    private lazy var text = add(CATextLayer())
    private var next = 0.0, shown = "", shownColor: NSColor?

    init(_ model: AppModel, font: NSFont, alignment: CATextLayerAlignmentMode, interval: Double, read: @escaping @MainActor (AppModel) -> Reading) {
        self.font = font; self.interval = interval; self.read = read
        super.init(model, .meters)
        text.font = font; text.fontSize = font.pointSize; text.alignmentMode = alignment; text.isWrapped = false
    }
    override func arrange() {
        let h = (font.ascender - font.descender + font.leading).rounded(.up)
        text.contentsScale = pixels
        text.frame = CGRect(x: 0, y: ((bounds.height - h) / 2 * pixels).rounded() / pixels, width: bounds.width, height: h)
        next = 0; shownColor = nil
    }
    override func livenessChanged() { next = 0 }
    override func refresh() {
        let now = CACurrentMediaTime()
        guard now >= next else { return }
        next = now + interval
        let r = read(model)
        if r.text != shown { shown = r.text; text.string = r.text }
        if r.color !== shownColor { shownColor = r.color; text.foregroundColor = color(r.color) }
    }
}

struct LiveText: View {
    let label: String
    var font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    var alignment = CATextLayerAlignmentMode.right
    var interval = 0.15
    let read: @MainActor (AppModel) -> LiveTextView.Reading
    var body: some View {
        Live(make: { m in
            let v = LiveTextView(m, font: font, alignment: alignment, interval: interval, read: read)
            v.spoken = { [read, label] in (label, read(m).text) }
            return v
        }).frame(height: (font.pointSize * 1.3).rounded(.up))
    }
}

// MARK: - Level meters

/// Sixty segments, -60 ... 0 dBFS. The segments are drawn once; an update only changes how many of them show.
final class SegmentMeterView: LiveView {
    private let read: @MainActor (MeterModel) -> MeterModel.Channel
    private lazy var dim = add(CALayer())
    private lazy var lit = add(CALayer())
    private lazy var hold = add(CALayer())
    private static let count = 60

    init(_ model: AppModel, read: @escaping @MainActor (MeterModel) -> MeterModel.Channel) { self.read = read; super.init(model, .meters); _ = (dim, lit, hold) }

    override func arrange() {
        layer?.backgroundColor = color(Ink.well); layer?.cornerRadius = 2
        dim.opacity = 0.45; hold.backgroundColor = color(Ink.text)
        let image = segments()
        dim.contents = image; lit.contents = image
    }
    override func refresh() {
        let c = read(model.meters)
        show(dim, LevelMeter.x(c.peak)); show(lit, min(LevelMeter.x(c.rms), LevelMeter.x(c.peak)))
        let x = LevelMeter.x(c.hold) * bounds.width
        hold.isHidden = x <= 2
        if x > 2 { hold.frame = CGRect(x: x - 1.5, y: 1, width: 1.5, height: max(bounds.height - 2, 0)) }
    }
    private func show(_ l: CALayer, _ level: CGFloat) {
        let part = (level * CGFloat(Self.count) + 0.5).rounded(.down) / CGFloat(Self.count)
        l.frame = CGRect(x: 0, y: 0, width: bounds.width * part, height: bounds.height)
        l.contentsRect = CGRect(x: 0, y: 0, width: part, height: 1)
    }
    private func segments() -> CGImage? {
        let s = pixels, w = Int(bounds.width * s), h = Int(bounds.height * s)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: CGFloat(w) / bounds.width, y: CGFloat(h) / bounds.height)
        let step = bounds.width / CGFloat(Self.count)
        for i in 0..<Self.count {
            let p = (CGFloat(i) + 0.5) / CGFloat(Self.count)
            ctx.setFillColor(color(p > LevelMeter.x(-3) ? Ink.danger : p > LevelMeter.x(-12) ? Ink.accent : Ink.ok))
            ctx.fill(CGRect(x: CGFloat(i) * step + 0.5, y: 1.5, width: max(step - 1, 0.5), height: bounds.height - 3))
        }
        return ctx.makeImage()
    }
}

/// Horizontal peak/RMS meter with the held peak as a number.
struct LevelMeter: View {
    enum Stage { case input, output }
    let stage: Stage, channel: Int
    let label: String
    init(_ stage: Stage, _ channel: Int) { self.stage = stage; self.channel = channel; label = channel == 0 ? "L" : "R" }
    static let floor: Float = -60
    static func x(_ db: Float) -> CGFloat { CGFloat(max(0, min(1, (db - floor) / -floor))) }
    var body: some View {
        let read: @MainActor (MeterModel) -> MeterModel.Channel = { [stage, channel] m in (stage == .output ? m.output : m.input)[channel] }
        HStack(spacing: 8) {
            Text(label).font(.readout).foregroundStyle(Theme.tertiary).frame(width: 10).accessibilityHidden(true)
            Live(make: { SegmentMeterView($0, read: read) }).frame(height: 12)
            LiveText(label: channel == 0 ? "Left level" : "Right level") { m in
                let hold = read(m.meters).hold
                return (hold <= -89 ? "−∞" : String(format: "%.1f", hold), Ink.secondary)
            }.frame(width: 38)
        }
    }
}

// MARK: - Bars

/// A bar that grows from one side, or a marker that slides along it.
final class LiveBarView: LiveView {
    enum Style { case leading, trailing, marker(CGFloat) }
    private let style: Style
    private let read: @MainActor (AppModel) -> (position: CGFloat, color: NSColor)
    private lazy var bar = add(CALayer())
    private var shownColor: NSColor?
    init(_ model: AppModel, _ style: Style, read: @escaping @MainActor (AppModel) -> (position: CGFloat, color: NSColor)) { self.style = style; self.read = read; super.init(model, .meters) }

    override func arrange() {
        let round: CGFloat = if case .trailing = style { 2 } else { bounds.height / 2 }
        layer?.backgroundColor = color(Ink.well); layer?.cornerRadius = round; bar.cornerRadius = round; shownColor = nil
    }
    override func refresh() {
        let r = read(model), w = bounds.width, h = bounds.height, p = min(max(r.position, 0), 1)
        switch style {
        case .leading: bar.frame = CGRect(x: 0, y: 0, width: w * p, height: h)
        case .trailing: bar.frame = CGRect(x: w * (1 - p), y: 0, width: w * p, height: h)
        case .marker(let size): bar.frame = CGRect(x: (w - size) * p, y: 0, width: size, height: h)
        }
        if r.color !== shownColor { shownColor = r.color; bar.backgroundColor = color(r.color) }
    }
}

// MARK: - Spectrum

final class SpectrumView: LiveView {
    struct Style: Equatable {
        var settings = AppSettings.Analyzer()
        var separate = false                    // left and right in their own colours, instead of the louder of the two
        var bottom: Float = -90
    }
    var style: Style { didSet { if style != oldValue { rearrange() } } }
    private lazy var before = [add(CAShapeLayer()), add(CAShapeLayer())]
    private lazy var areas = [add(CAShapeLayer()), add(CAShapeLayer())]
    private lazy var holds = [add(CAShapeLayer()), add(CAShapeLayer())]
    private lazy var lines = [add(CAShapeLayer()), add(CAShapeLayer())]

    init(_ model: AppModel, _ style: Style) { self.style = style; super.init(model, .spectrum); _ = (before, areas, holds, lines) }

    override func arrange() {
        let s = style.separate
        for i in 0...1 {
            let ink = i == 0 ? Ink.accent : Ink.right
            stroke(before[i], s ? color(ink, 0.7) : color(Ink.right, 0.55), 1); before[i].lineDashPattern = s ? [3, 3] : nil
            areas[i].fillColor = s ? color(ink, 0.14) : color(Ink.secondary, 0.24)
            stroke(holds[i], s ? color(ink, 0.4) : color(Ink.secondary, 0.35), 1)
            stroke(lines[i], color(ink), 1.5)
        }
    }
    private func stroke(_ l: CAShapeLayer, _ c: CGColor, _ width: CGFloat) { l.fillColor = nil; l.strokeColor = c; l.lineWidth = width; l.lineJoin = .round }

    override func refresh() {
        let pre = model.analyzer.pre, post = model.analyzer.post, s = style.settings
        let down = layer?.contentsAreFlipped() == true
        func set(_ l: CAShapeLayer, _ v: [Float], area: Bool = false) { l.path = v.count > 1 ? path(v, area, down) : nil }
        if style.separate {
            set(before[0], s.showPre ? pre.left : []); set(before[1], s.showPre ? pre.right : [])
            set(areas[0], s.showPost ? post.left : [], area: true); set(areas[1], s.showPost ? post.right : [], area: true)
            set(holds[0], s.showPost && s.peakHold ? post.peakLeft : []); set(holds[1], s.showPost && s.peakHold ? post.peakRight : [])
            set(lines[0], s.showPost ? post.left : []); set(lines[1], s.showPost ? post.right : [])
        } else {
            set(before[0], s.showPre ? louder(pre.left, pre.right) : [])
            set(areas[0], s.showPost ? louder(post.left, post.right) : [], area: true)
            set(holds[0], s.showPost && s.peakHold ? louder(post.peakLeft, post.peakRight) : [])
            for l in [before[1], areas[1], holds[1], lines[0], lines[1]] where l.path != nil { l.path = nil }
        }
    }
    private func louder(_ a: [Float], _ b: [Float]) -> [Float] { a.count == b.count ? zip(a, b).map(max) : a }
    private func path(_ v: [Float], _ area: Bool, _ down: Bool) -> CGPath {
        let w = bounds.width / CGFloat(v.count - 1), h = bounds.height
        func y(_ part: CGFloat) -> CGFloat { down ? h * part : h * (1 - part) }
        var points = v.indices.map { CGPoint(x: w * CGFloat($0), y: y(CGFloat(min(max(v[$0] / style.bottom, 0), 1)))) }
        if area { points.append(CGPoint(x: bounds.width, y: y(1))); points.append(CGPoint(x: 0, y: y(1))) }
        let p = CGMutablePath(); p.addLines(between: points); if area { p.closeSubpath() }
        return p
    }
}

// MARK: - Stereo field

/// The dots of the goniometer: 512 recent samples of the actual output.
final class StereoDotsView: LiveView {
    private lazy var dots = add(CALayer())
    private var canvas: CGContext?
    private var left = [Float](repeating: 0, count: 1024), right = [Float](repeating: 0, count: 1024)
    init(_ model: AppModel) { super.init(model, [.meters, .samples]) }

    override func arrange() {
        let w = Int(bounds.width * pixels), h = Int(bounds.height * pixels)
        dots.frame = bounds
        canvas = CGContext(data: nil, width: max(w, 1), height: max(h, 1), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        canvas?.scaleBy(x: pixels, y: pixels)
        canvas?.setFillColor(color(Ink.accent, 0.75))
    }
    override func refresh() {
        guard let canvas else { return }
        canvas.clear(bounds)
        if model.engineInfo.state == .active, st_kernel_copy_analyzer(model.engine.kernel, true, &left, &right, 1024) {
            let r = StereoField.radius(bounds.size), cx = bounds.midX, cy = bounds.midY
            canvas.fill(stride(from: 0, to: 1024, by: 2).map { i in
                let side = CGFloat(right[i] - left[i]) * 0.7071, mid = CGFloat(left[i] + right[i]) * 0.7071, m = max(1, (side * side + mid * mid).squareRoot())
                return CGRect(x: cx + side / m * r - 0.75, y: cy + mid / m * r - 0.75, width: 1.5, height: 1.5)     // the bitmap counts upwards
            })
        }
        dots.contents = canvas.makeImage()
    }
}

// MARK: - Visibility without drawing

/// Reports whether the surrounding view can be seen.
final class VisibilityView: LiveView {
    var changed: @MainActor (Bool) -> Void = { _ in }
    init(_ model: AppModel) { super.init(model, []) }
    override func livenessChanged() { changed(isLive) }
}
