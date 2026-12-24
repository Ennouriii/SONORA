//  LatencyView.swift — the latency test: runs it, shows what was measured and applies the best result.
import SwiftUI

struct LatencyView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Measure Latency").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
            Text("SawTone tries \(LatencyTest.setups.count) ways to route sound to the current output and measures each one with a quiet hiss. This takes one to two minutes. Your EQ and effects pause, and other apps play directly meanwhile.")
                .font(.label).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            if let p = model.latency.progress { progress(p) }
            if let why = model.latency.problem { Label(why, systemImage: "exclamationmark.triangle").font(.label).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true) }
            if let r = model.latency.report { results(r) }
            buttons
        }
        .padding(20).frame(width: 580).background(Theme.background).tint(Theme.accent)
        .interactiveDismissDisabled(model.isMeasuring)
    }

    private func progress(_ p: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: p).progressViewStyle(.linear)
            Text(model.latency.step).font(.caption11).foregroundStyle(Theme.tertiary)
        }
    }

    private func results(_ r: LatencyTest.Report) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(r.best.map { "Fastest clean setup on \(r.deviceName): \(Self.ms($0.delayMs)) added" } ?? "No setup ran cleanly on \(r.deviceName).").font(.panelTitle).foregroundStyle(Theme.text)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 5) {
                GridRow { Text("Route"); Text("Buffer"); Text("Added delay"); Text("Result") }.font(.caption11).foregroundStyle(Theme.tertiary)
                ForEach(Array(r.results.enumerated()), id: \.offset) { _, x in row(x, isBest: x == r.best) }
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
    }
    private func row(_ x: LatencyResult, isBest: Bool) -> some View {
        GridRow {
            Text(x.setup.route.title).fixedSize()
            Text("\(x.usedFrames > 0 ? x.usedFrames : x.setup.frames)")
            Text(x.problem == nil ? Self.ms(x.delayMs) : "–")
            Text(x.problem ?? (x.isStable ? "Clean for \(Int(x.seconds.rounded())) s" : "Dropouts")).fixedSize(horizontal: false, vertical: true)
        }.font(.readout).foregroundStyle(isBest ? Theme.accent : x.isStable ? Theme.text : Theme.tertiary)
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if model.latency.report != nil { Button("Show Report in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.latencyReportFile]) }.buttonStyle(QuietButton()) }
            Spacer()
            if model.isMeasuring { Button("Stop") { model.stopMeasuring() }.buttonStyle(QuietButton()) }
            else {
                Button("Close") { dismiss() }.buttonStyle(QuietButton())
                Button(model.latency.report == nil ? "Start" : "Measure Again") { model.measureLatency() }.buttonStyle(QuietButton(prominent: model.latency.report?.best == nil))
                if let best = model.latency.report?.best {
                    Button("Use \(Self.ms(best.delayMs)) Setup") { model.useMeasuredSetup(); dismiss() }.buttonStyle(QuietButton(prominent: true)).help(model.settings.lowCPU ? "Also turns Low CPU mode off" : "")
                }
            }
        }
    }
    private static func ms(_ v: Double) -> String { String(format: "%.1f ms", v) }
}
