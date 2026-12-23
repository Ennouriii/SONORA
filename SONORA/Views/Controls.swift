//  Controls.swift — shared building blocks.
import SwiftUI

/// A titled surface.
struct Panel<Content: View, Trailing: View>: View {
    var title: String?
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title { HStack(spacing: 8) { Text(title).font(.panelTitle).foregroundStyle(Theme.text); Spacer(minLength: 8); trailing } }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.stroke.opacity(0.6)))
    }
}
extension Panel where Trailing == EmptyView {
    init(_ title: String? = nil, @ViewBuilder content: () -> Content) { self.init(title: title, trailing: { EmptyView() }, content: content) }
}

/// Section scaffold: heading, optional actions, scrolling content.
struct Page<Content: View, Actions: View>: View {
    let title: String
    @ViewBuilder var actions: Actions
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) { Text(title).font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text); Spacer(); actions }
                .padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 12)
            ScrollView { VStack(alignment: .leading, spacing: 14) { content }.padding(.horizontal, 22).padding(.bottom, 22) }
        }
    }
}
extension Page where Actions == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) { self.init(title: title, actions: { EmptyView() }, content: content) }
}

/// Click-to-edit number. Return or leaving the field commits; Escape reverts; arrows step.
struct NumberField: View {
    let value: Double
    let range: ClosedRange<Double>
    var step = 1.0
    var percent = false
    var width: CGFloat = 64
    var alignment = TextAlignment.trailing
    var compact = false
    let label: String
    let format: (Double) -> String
    let commit: (Double) -> Void
    @State private var text = ""
    @State private var invalid = false
    @FocusState private var focused: Bool

    var body: some View {
        field
            .focused($focused)
            .onAppear { text = format(value) }
            .onChange(of: value) { if !focused { text = format(value) } }
            .onChange(of: focused) { if focused { invalid = false } else { submit(); text = format(value) } }
            .onChange(of: text) { if focused { let v = Format.parse(text, percent: percent); invalid = v == nil || !range.contains(v!) } }
            .onSubmit { submit(); focused = false }
            .onExitCommand { text = format(value); invalid = false; focused = false }
            .onKeyPress(.upArrow) { nudge(1) }.onKeyPress(.downArrow) { nudge(-1) }
            .help("Allowed: \(format(range.lowerBound)) to \(format(range.upperBound))")
            .accessibilityLabel(label)
    }
    private var field: some View {
        let font: Font = compact ? .system(size: 10, weight: .medium).monospacedDigit() : .readout
        let border: Color = invalid ? Theme.danger : (focused ? Theme.accent : Theme.stroke.opacity(0.7))
        return TextField("", text: $text)
            .textFieldStyle(.plain).font(font).multilineTextAlignment(alignment)
            .foregroundStyle(invalid ? Theme.danger : Theme.text)
            .padding(.horizontal, compact ? 2 : 5).padding(.vertical, 3)
            .frame(width: width)
            .background(focused ? Theme.raised : Theme.well, in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(border))
    }
    private func submit() {
        defer { invalid = false }
        guard text != format(value), let v = Format.parse(text, percent: percent) else { return }
        commit(min(max(v, range.lowerBound), range.upperBound))
    }
    private func nudge(_ d: Double) -> KeyPress.Result {
        let v = min(max((Format.parse(text, percent: percent) ?? value) + d * step, range.lowerBound), range.upperBound)
        commit(v); text = format(v); return .handled
    }
}

/// Label, horizontal slider and number field. Double-click the track to reset.
struct ParameterSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var reset = 0.0
    var step = 1.0
    var logarithmic = false
    var percent = false
    var labelWidth: CGFloat = 116
    var format: (Double) -> String
    var body: some View {
        HStack(spacing: 10) {
            Text(label).font(.label).foregroundStyle(Theme.secondary).frame(width: labelWidth, alignment: .leading)
            HorizontalSlider(value: $value, range: range, reset: reset, logarithmic: logarithmic, label: label, format: format)
            NumberField(value: value, range: range, step: step, percent: percent, width: 72, label: label, format: format) { value = $0 }
        }
    }
}

struct HorizontalSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var reset: Double?
    var logarithmic = false
    let label: String
    var format: (Double) -> String = { String(format: "%.1f", $0) }
    @Environment(\.isEnabled) private var enabled

    private func position(_ v: Double) -> Double {
        let x = logarithmic ? log(v / range.lowerBound) / log(range.upperBound / range.lowerBound) : (v - range.lowerBound) / (range.upperBound - range.lowerBound)
        return min(max(x, 0), 1)
    }
    private func value(at x: Double) -> Double {
        let x = min(max(x, 0), 1)
        return logarithmic ? range.lowerBound * pow(range.upperBound / range.lowerBound, x) : range.lowerBound + x * (range.upperBound - range.lowerBound)
    }
    var body: some View {
        GeometryReader { g in
            let w = g.size.width - 12, x = 6 + w * position(value), origin = 6 + w * (range.contains(0) && !logarithmic ? position(0) : 0)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.well).frame(height: 4).overlay(Capsule().strokeBorder(Theme.stroke.opacity(0.6)))
                Capsule().fill(enabled ? Theme.accent : Theme.tertiary).frame(width: max(abs(x - origin), 0), height: 4).offset(x: min(x, origin))
                RoundedRectangle(cornerRadius: 3).fill(Theme.raised).overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.stroke))
                    .overlay(Rectangle().fill(enabled ? Theme.accent : Theme.tertiary).frame(width: 1.5, height: 8))
                    .frame(width: 12, height: 18).shadow(color: .black.opacity(0.25), radius: 1, y: 1).offset(x: x - 6)
            }
            .frame(maxHeight: .infinity).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value = value(at: (Double($0.location.x) - 6) / Double(w)) })
            .simultaneousGesture(TapGesture(count: 2).onEnded { if let reset { value = reset } })
        }
        .frame(height: 20).opacity(enabled ? 1 : 0.5)
        .accessibilityElement().accessibilityLabel(label).accessibilityValue(format(value))
        .accessibilityAdjustableAction { d in value = value(at: position(value) + (d == .increment ? 0.02 : -0.02)) }
    }
}

/// Vertical console fader with a detented zero line.
struct VerticalFader: View {
    @Binding var value: Double
    var range = EQBand.gainRange
    var active = true
    var capWidth: CGFloat = 30
    let label: String
    @State private var dragStart: Double?
    @FocusState private var focused: Bool
    private static let inset: CGFloat = 11      // half the cap, so it never leaves the track
    private var span: Double { range.upperBound - range.lowerBound }
    private var tint: Color { active ? Theme.accent : Theme.tertiary }

    var body: some View {
        GeometryReader { g in
            ZStack {
                Canvas { ctx, size in drawTrack(ctx, size) }
                cap.position(x: g.size.width / 2, y: y(value, g.size.height))
            }
            .contentShape(Rectangle())
            .gesture(drag(height: g.size.height - 2 * Self.inset))
            .simultaneousGesture(TapGesture(count: 2).onEnded { value = 0 })
        }
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress(.upArrow) { bump(0.5) }.onKeyPress(.downArrow) { bump(-0.5) }.onKeyPress("0") { value = 0; return .handled }
        .help("Drag to set gain. Hold Shift for fine control, double-click for 0 dB.")
        .accessibilityElement().accessibilityLabel(label).accessibilityValue(Format.db(value))
        .accessibilityAdjustableAction { _ = bump($0 == .increment ? 0.5 : -0.5) }
    }

    private func y(_ gain: Double, _ height: CGFloat) -> CGFloat {
        let fraction = CGFloat((range.upperBound - gain) / span)
        return Self.inset + (height - 2 * Self.inset) * fraction
    }
    private func drawTrack(_ ctx: GraphicsContext, _ size: CGSize) {
        let mid = size.width / 2, usable = size.height - 2 * Self.inset
        var ticks = Path()
        for i in 0...8 {
            let ty = Self.inset + usable * CGFloat(i) / 8
            let length: CGFloat = i == 4 ? 11 : (i % 2 == 0 ? 7 : 4)
            for side: CGFloat in [-1, 1] {
                ticks.move(to: CGPoint(x: mid + side * 9, y: ty))
                ticks.addLine(to: CGPoint(x: mid + side * (9 + length), y: ty))
            }
        }
        ctx.stroke(ticks, with: .color(Theme.stroke), lineWidth: 1)
        let slot = Path(roundedRect: CGRect(x: mid - 2.5, y: 8, width: 5, height: size.height - 16), cornerRadius: 2.5)
        ctx.fill(slot, with: .color(Theme.well)); ctx.stroke(slot, with: .color(Theme.stroke), lineWidth: 1)
        let now = y(value, size.height), zero = y(0, size.height)
        ctx.fill(Path(CGRect(x: mid - 1.5, y: min(now, zero), width: 3, height: abs(now - zero))), with: .color(tint))
    }
    private var cap: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(LinearGradient(colors: [Theme.raised, Theme.panel], startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(focused ? Theme.accent : Theme.stroke))
            .overlay(Rectangle().fill(tint).frame(height: 2).padding(.horizontal, 4))
            .frame(width: capWidth, height: 18)
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
    }
    private func drag(height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 1).onChanged { d in
            focused = true
            let start = dragStart ?? value
            dragStart = start
            let fine = NSEvent.modifierFlags.contains(.shift)
            let change = Double(d.translation.height / height) * span * (fine ? 0.2 : 1)
            var v = start - change
            if !fine, abs(v) < 0.4 { v = 0 }
            value = clamped(v)
        }.onEnded { _ in dragStart = nil }
    }
    private func clamped(_ v: Double) -> Double { min(max((v * 10).rounded() / 10, range.lowerBound), range.upperBound) }
    private func bump(_ d: Double) -> KeyPress.Result { value = clamped(value + d); return .handled }
}

/// Rotary control. Drag up/down or sideways, double-click to reset, arrows to step.
struct Knob: View {
    /// Normalised position, 0 ... 1.
    @Binding var position: Double
    var origin = 0.0                            // where the lit arc starts
    var reset = 0.5
    var detent: Double?
    let label: String
    let valueText: String
    var active = true
    @State private var start: Double?
    @FocusState private var focused: Bool
    private var tint: Color { active ? Theme.accent : Theme.tertiary }
    private func angle(_ p: Double) -> Angle { .degrees(-225 + 270 * p) }

    var body: some View {
        ZStack {
            Canvas { ctx, size in drawScale(ctx, size) }
            Circle().fill(LinearGradient(colors: [Theme.raised, Theme.panel], startPoint: .top, endPoint: .bottom))
                .overlay(Circle().strokeBorder(focused ? Theme.accent : Theme.stroke))
                .padding(9).shadow(color: .black.opacity(0.35), radius: 3, y: 2)
            Capsule().fill(tint).frame(width: 3, height: 11).offset(y: -13).rotationEffect(angle(position) + .degrees(90))
        }
        .frame(width: 62, height: 62).contentShape(Circle())
        .gesture(drag)
        .simultaneousGesture(TapGesture(count: 2).onEnded { position = reset })
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress(.upArrow) { step(0.02) }.onKeyPress(.downArrow) { step(-0.02) }
        .onKeyPress(.rightArrow) { step(0.02) }.onKeyPress(.leftArrow) { step(-0.02) }
        .help("Drag to adjust. Hold Shift for fine control, double-click to reset.")
        .accessibilityElement().accessibilityLabel(label).accessibilityValue(valueText)
        .accessibilityAdjustableAction { _ = step($0 == .increment ? 0.02 : -0.02) }
    }

    private func drawScale(_ ctx: GraphicsContext, _ size: CGSize) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2), r = min(size.width, size.height) / 2 - 3
        func arc(_ a: Double, _ b: Double) -> Path {
            Path { $0.addArc(center: c, radius: r, startAngle: angle(min(a, b)), endAngle: angle(max(a, b)), clockwise: false) }
        }
        func point(_ p: Double, _ radius: CGFloat) -> CGPoint {
            let a = CGFloat(angle(p).radians)
            return CGPoint(x: c.x + cos(a) * radius, y: c.y + sin(a) * radius)
        }
        ctx.stroke(arc(0, 1), with: .color(Theme.well), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        if abs(position - origin) > 0.002 { ctx.stroke(arc(origin, position), with: .color(tint), style: StrokeStyle(lineWidth: 3, lineCap: .round)) }
        if let detent {
            var mark = Path(); mark.move(to: point(detent, r - 4)); mark.addLine(to: point(detent, r + 3))
            ctx.stroke(mark, with: .color(Theme.secondary), lineWidth: 1.5)
        }
    }
    private var drag: some Gesture {
        DragGesture(minimumDistance: 1).onChanged { d in
            focused = true
            let from = start ?? position
            start = from
            let travel: Double = NSEvent.modifierFlags.contains(.shift) ? 900 : 180
            var p = min(max(from + Double(d.translation.width - d.translation.height) / travel, 0), 1)
            if let detent, abs(p - detent) < 0.018 { p = detent }
            position = p
        }.onEnded { _ in start = nil }
    }
    private func step(_ d: Double) -> KeyPress.Result { position = min(max(position + d, 0), 1); return .handled }
}

/// Switch that stays lit while another app is in front; AppKit's own turns grey, which reads as "off".
/// Draws no label, so give the toggle a title for VoiceOver.
struct LitSwitch: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size
    func makeBody(configuration c: ToggleStyleConfiguration) -> some View {
        let h: CGFloat = size == .mini ? 14 : (size == .small ? 17 : 21)
        return Button { c.isOn.toggle() } label: {
            Capsule().fill(c.isOn ? Theme.accent : Theme.well)
                .overlay(Capsule().strokeBorder(c.isOn ? Color.clear : Theme.stroke))
                .overlay(alignment: c.isOn ? .trailing : .leading) {
                    Circle().fill(c.isOn ? Theme.onAccent : Theme.secondary).padding(size == .mini ? 2 : 3)
                }
                .frame(width: h * 1.85, height: h).contentShape(Rectangle())
        }
        .buttonStyle(.plain).opacity(enabled ? 1 : 0.4).animation(.easeOut(duration: 0.12), value: c.isOn)
        .accessibilityRepresentation { Toggle(isOn: c.$isOn) { c.label } }
    }
}
struct LitCheckbox: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: ToggleStyleConfiguration) -> some View {
        Button { c.isOn.toggle() } label: {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3).fill(c.isOn ? Theme.accent : Theme.well)
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(c.isOn ? Color.clear : Theme.stroke))
                    .overlay { if c.isOn { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.onAccent) } }
                    .frame(width: 14, height: 14)
                c.label
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).opacity(enabled ? 1 : 0.4)
        .accessibilityRepresentation { Toggle(isOn: c.$isOn) { c.label } }
    }
}

/// Small illuminated latch used for enable/bypass.
struct LampToggle: View {
    @Binding var isOn: Bool
    let label: String
    var body: some View {
        Button { isOn.toggle() } label: {
            RoundedRectangle(cornerRadius: 3).fill(isOn ? Theme.accent : Theme.well).overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(isOn ? Theme.accent : Theme.stroke))
                .frame(width: 22, height: 9).padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label).accessibilityValue(isOn ? "On" : "Off").help(isOn ? "On" : "Off")
    }
}

struct SwitchRow: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool
    var body: some View {
        HStack { VStack(alignment: .leading, spacing: 2) { Text(title).font(.label).foregroundStyle(Theme.text); if let detail { Text(detail).font(.caption11).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true) } }
            Spacer(minLength: 16); Toggle(title, isOn: $isOn).toggleStyle(LitSwitch()).controlSize(.small) }
    }
}

struct SettingRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var control: Control
    var body: some View {
        HStack { VStack(alignment: .leading, spacing: 2) { Text(title).font(.label).foregroundStyle(Theme.text); if let detail { Text(detail).font(.caption11).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true) } }
            Spacer(minLength: 16); control }
    }
}

struct QuietButton: ButtonStyle {
    var prominent = false
    var danger = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: ButtonStyleConfiguration) -> some View {
        c.label.font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize()
            .foregroundStyle(prominent ? Theme.onAccent : danger ? Theme.danger : Theme.text)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(prominent ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(prominent ? .clear : Theme.stroke))
            .opacity(!enabled ? 0.45 : c.isPressed ? 0.75 : 1)
    }
}

/// Horizontal peak/RMS meter, -60 ... 0 dBFS.
struct LevelMeter: View {
    let channel: MeterModel.Channel
    let label: String
    static let floor: Float = -60
    static func x(_ db: Float) -> CGFloat { CGFloat(max(0, min(1, (db - floor) / -floor))) }
    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.readout).foregroundStyle(Theme.tertiary).frame(width: 10)
            Canvas { ctx, s in
                ctx.fill(Path(roundedRect: .init(origin: .zero, size: s), cornerRadius: 2), with: .color(Theme.well))
                // One path per colour and brightness: resolving a colour costs more than drawing the segments.
                let n = 60, w = s.width / CGFloat(n), peak = Self.x(channel.peak), rms = Self.x(channel.rms)
                var lit = [Path(), Path(), Path()], dim = lit
                for i in 0..<n {
                    let p = (CGFloat(i) + 0.5) / CGFloat(n)
                    guard p <= peak else { break }
                    let zone = p > Self.x(-3) ? 2 : p > Self.x(-12) ? 1 : 0, r = CGRect(x: CGFloat(i) * w + 0.5, y: 1.5, width: w - 1, height: s.height - 3)
                    if p <= rms { lit[zone].addRect(r) } else { dim[zone].addRect(r) }
                }
                for (zone, color) in [Theme.ok, Theme.accent, Theme.danger].enumerated() {
                    if !lit[zone].isEmpty { ctx.fill(lit[zone], with: .color(color)) }
                    if !dim[zone].isEmpty { ctx.fill(dim[zone], with: .color(color.opacity(0.45))) }
                }
                let h = Self.x(channel.hold) * s.width
                if h > 2 { ctx.fill(Path(.init(x: h - 1.5, y: 1, width: 1.5, height: s.height - 2)), with: .color(Theme.text)) }
            }.frame(height: 12)
            Text(channel.hold <= -89 ? "−∞" : String(format: "%.1f", channel.hold)).font(.readout).foregroundStyle(Theme.secondary).frame(width: 38, alignment: .trailing)
        }
        .accessibilityElement().accessibilityLabel("\(label) level").accessibilityValue("\(Int(channel.peak)) decibels")
    }
}

struct MeterScale: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width - 64
            ForEach([-60, -48, -36, -24, -12, -6, 0], id: \.self) { d in Text("\(d)").font(.system(size: 9).monospacedDigit()).foregroundStyle(Theme.tertiary).position(x: 18 + LevelMeter.x(Float(d)) * w, y: 5) }
        }.frame(height: 11)
    }
}

struct EmptyNote: View {
    let title: String, text: String
    var body: some View { VStack(alignment: .leading, spacing: 4) { Text(title).font(.panelTitle).foregroundStyle(Theme.text); Text(text).font(.label).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true) }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6) }
}

struct PresetPicker: View {
    @Environment(AppModel.self) private var model
    let title: String
    let selection: UUID?
    var none: String?
    let choose: (UUID?) -> Void
    var body: some View {
        Picker(title, selection: Binding(get: { selection }, set: choose)) {
            if let none { Text(none).tag(UUID?.none) }
            else if selection == nil { Text("Choose…").tag(UUID?.none) }
            ForEach(model.presets) { Text($0.name).tag(UUID?.some($0.id)) }
        }.labelsHidden().controlSize(.small)
    }
}

/// Keeps meters / analyzer running only while the view is on screen.
struct LiveData: ViewModifier {
    @Environment(AppModel.self) private var model
    var meters = true, spectrum = false
    func body(content: Content) -> some View {
        content.onAppear { if meters { model.meters.attach() }; if spectrum { model.analyzer.attach() } }
            .onDisappear { if meters { model.meters.detach() }; if spectrum { model.analyzer.detach() } }
    }
}
extension View { func live(meters: Bool = true, spectrum: Bool = false) -> some View { modifier(LiveData(meters: meters, spectrum: spectrum)) } }
