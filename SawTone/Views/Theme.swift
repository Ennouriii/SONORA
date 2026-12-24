//  Theme.swift — charcoal chassis, amber signal light. One palette for dark and light.
import SwiftUI

enum Theme {
    static let background = Color(nsColor: Ink.background)
    static let sidebar = Color(nsColor: Ink.sidebar)
    static let panel = Color(nsColor: Ink.panel)
    static let well = Color(nsColor: Ink.well)
    static let raised = Color(nsColor: Ink.raised)
    static let stroke = Color(nsColor: Ink.stroke)
    static let text = Color(nsColor: Ink.text)
    static let secondary = Color(nsColor: Ink.secondary)
    static let tertiary = Color(nsColor: Ink.tertiary)
    static let accent = Color(nsColor: Ink.accent)
    static let onAccent = Color(nsColor: Ink.onAccent)
    static let right = Color(nsColor: Ink.right)     // right channel and "before" traces
    static let headphones = Color(nsColor: Ink.headphones)     // the headphone correction in the graph
    static let ok = Color(nsColor: Ink.ok)
    static let danger = Color(nsColor: Ink.danger)
}

/// The same palette for AppKit and Core Animation. Resolve it in the appearance of the view that uses it.
enum Ink {
    static let background = dynamic(0x16171A, 0xEDECE8)
    static let sidebar = dynamic(0x1B1C20, 0xE3E1DB)
    static let panel = dynamic(0x202226, 0xF8F7F4)
    static let well = dynamic(0x121316, 0xE6E4DE)
    static let raised = dynamic(0x2B2D33, 0xFFFFFF)
    static let stroke = dynamic(0x33363C, 0xD2CFC8)
    static let text = dynamic(0xECEBE7, 0x1D1E20)
    static let secondary = dynamic(0xA2A5AB, 0x575A60)
    static let tertiary = dynamic(0x74777E, 0x83868B)
    static let accent = dynamic(0xF2A541, 0xB9690A)
    static let onAccent = dynamic(0x1A1408, 0xFFFFFF)
    static let right = dynamic(0x62B6C7, 0x1F7F93)
    static let headphones = dynamic(0xA79BEA, 0x5F4DBE)
    static let ok = dynamic(0x7CC47F, 0x35813A)
    static let danger = dynamic(0xEE6352, 0xC03524)

    static func dynamic(_ dark: UInt32, _ light: UInt32) -> NSColor {
        func c(_ v: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
        return NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? c(dark) : c(light) }
    }
}

extension Font {
    static let readout = Font.system(size: 11, weight: .medium).monospacedDigit()
    static let caption11 = Font.system(size: 11)
    static let label = Font.system(size: 12)
    static let panelTitle = Font.system(size: 13, weight: .semibold)
}

enum Format {
    static func hz(_ f: Double) -> String {
        if f >= 1000 { let k = f / 1000; return (k == k.rounded() ? String(format: "%.0f", k) : String(format: k * 10 == (k * 10).rounded() ? "%.1f" : "%.2f", k)) + " kHz" }
        return (f == f.rounded() ? String(format: "%.0f", f) : String(format: "%.1f", f)) + " Hz"
    }
    /// Narrow form for the fader bank: 31, 1k, 1.25k
    static func shortHz(_ f: Double) -> String {
        guard f >= 1000 else { return f == f.rounded() ? String(format: "%.0f", f) : String(format: "%.1f", f) }
        let k = f / 1000
        return (k == k.rounded() ? String(format: "%.0f", k) : k * 10 == (k * 10).rounded() ? String(format: "%.1f", k) : String(format: "%.2f", k)) + "k"
    }
    static func signed(_ g: Double) -> String { abs(g) < 0.05 ? "0.0" : String(format: "%+.1f", g) }
    static func db(_ g: Double) -> String { abs(g) < 0.05 ? "0.0 dB" : String(format: "%+.1f dB", g) }
    static func percent(_ v: Double) -> String { String(format: "%.0f %%", v * 100) }
    static func q(_ v: Double) -> String { String(format: "%.2f", v) }
    static func gainOrOff(_ g: Double, floor: Double) -> String { g <= floor ? "−∞ dB" : db(g) }
    /// Accepts "1000", "1k", "1.5 kHz", "-3,5 dB", "80 %".
    static func parse(_ s: String, percent: Bool = false) -> Double? {
        var t = s.lowercased().replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
        let kilo = t.contains("k")
        t = String(t.filter { $0.isNumber || ".-+".contains($0) })
        guard var v = Double(t), v.isFinite else { return nil }
        if kilo { v *= 1000 }
        return percent ? v / 100 : v
    }
}
