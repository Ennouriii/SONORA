//  HeadphonesView.swift
import Charts
import SwiftUI

struct HeadphonesView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Page(title: "Headphones", actions: {
            Button("New Profile") { model.newHeadphoneProfile() }.buttonStyle(QuietButton()).help("Creates a blank profile with one filter, ready to name and adjust")
            Button("Import AutoEQ Profile…") { model.chooseHeadphoneFiles() }.buttonStyle(QuietButton())
        }) {
            HStack(alignment: .top, spacing: 14) {
                Panel("Models") { HeadphoneList().frame(height: 440) }.frame(width: 300)
                VStack(spacing: 14) {
                    selectedPanel
                    if let i = model.headphones.firstIndex(where: { $0.id == model.sound.headphone.profileID }) { FilterEditor(profile: $model.headphones[i]) }
                    Panel("About the measurements") { Text(HeadphoneDatabase.bundled.license + " Where several people measured a model, AutoEQ’s recommended result is included. SawTone contains no measurements of its own.").font(.caption11).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true) }
                }
            }
        }
    }
    private var selectedPanel: some View {
        @Bindable var model = model
        let selected = model.selectedHeadphone
        return Panel(title: selected?.name ?? "No headphones selected", trailing: { Toggle("Correction", isOn: $model.sound.headphone.enabled).toggleStyle(LitSwitch()).controlSize(.small).disabled(selected == nil) }) {
            if let p = selected {
                CorrectionChart(profile: p, sampleRate: model.engineInfo.sampleRate).frame(height: 200)
                HStack { Text("Measured by \(p.source)").font(.caption11).foregroundStyle(Theme.tertiary); Spacer(); Text("\(p.filters.count) filters · preamp \(Format.db(p.preamp))").font(.readout).foregroundStyle(Theme.secondary) }
                HStack {
                    if let d = model.currentOutput { Label("Remembered for \(d.name). Every output keeps its own choice.", systemImage: d.transport.symbol).font(.caption11).foregroundStyle(Theme.secondary) }
                    Spacer()
                    Button("Copy to My Profiles") { var c = p; c.id = UUID(); c.name += " (custom)"; c.source = "Custom, based on \(p.source)"; model.headphones.append(c); model.sound.headphone.profileID = c.id }.buttonStyle(QuietButton()).help("Makes a copy whose filters you can change")
                }
            } else { EmptyNote(title: "Choose your headphones", text: "The correction evens out the measured response of your model. It runs after the equalizer, so presets and faders stay as they are. SawTone remembers the choice for each output.") }
        }
    }
}

/// Every known model, with a search field. Choosing one turns the correction on.
struct HeadphoneList: View {
    @Environment(AppModel.self) private var model
    var startsInSearch = false
    var chosen: () -> Void = {}
    @State private var search = ""
    @FocusState private var searching: Bool
    var body: some View {
        let all = HeadphoneDatabase.bundled.models, mine = Self.matches(model.headphones.map(\.model), search), included = Self.matches(all, search)
        VStack(spacing: 10) {
            TextField("Search \(all.count.formatted()) models", text: $search).textFieldStyle(.roundedBorder).controlSize(.small).focused($searching)
            // In picker form (the main window popover) profiles are chosen here, so a new one can also start here.
            if startsInSearch { Button("New Profile") { model.newHeadphoneProfile(); chosen() }.buttonStyle(QuietButton()).help("Creates a blank profile with one filter, ready to name and adjust").frame(maxWidth: .infinity, alignment: .leading) }
            // The chosen model stands first instead of being scrolled to: macOS 15 shows nothing after a jump that far.
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if search.isEmpty, let now = model.selectedHeadphone?.model { header("Chosen"); row(now) }
                    if !mine.isEmpty { header("My profiles"); ForEach(mine) { m in row(m).contextMenu { Button("Delete") { delete(m.id) } } } }
                    if !included.isEmpty { header("Included"); ForEach(included) { row($0) } }
                    if mine.isEmpty && included.isEmpty { Text("No model matches “\(search)”. You can import its AutoEQ ParametricEQ.txt file.").font(.label).foregroundStyle(Theme.secondary).padding(6) }
                }
            }
            .onAppear { if startsInSearch { searching = true } }
        }
    }
    /// Every word has to appear somewhere in the name, in any order. Accents do not matter.
    static func matches(_ p: [HeadphoneModel], _ search: String) -> [HeadphoneModel] {
        let words = search.split(separator: " ")
        return words.isEmpty ? p : p.filter { h in words.allSatisfy { h.name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
    }
    private func header(_ t: String) -> some View { Text(t).font(.caption11).foregroundStyle(Theme.tertiary).padding(.top, 6).padding(.leading, 6) }
    private func delete(_ id: UUID) { if model.sound.headphone.profileID == id { model.sound.headphone = .init() }; model.headphones.removeAll { $0.id == id } }
    private func row(_ p: HeadphoneModel) -> some View {
        let on = model.sound.headphone.profileID == p.id
        return Button { model.sound.headphone = .init(enabled: true, profileID: p.id); chosen() } label: { Text(p.name).font(.label).foregroundStyle(on ? Theme.accent : Theme.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).frame(height: 23).background(on ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 4)).contentShape(Rectangle()) }
            .buttonStyle(.plain).help("\(p.name), measured by \(p.source)")
    }
}

struct CorrectionChart: View {
    let profile: HeadphoneProfile
    let sampleRate: Double
    private struct Point: Identifiable { let id: Double; let db: Double }
    var body: some View {
        let grid = FrequencyResponse.grid(160), r = FrequencyResponse.correction(profile, at: grid, sampleRate: sampleRate)
        let points = zip(grid, r).map { Point(id: $0, db: $1) }, low = min(-15, (r.min() ?? 0) - 2), high = max(6, (r.max() ?? 0) + 2)
        Chart {
            RuleMark(y: .value("Zero", 0)).foregroundStyle(Theme.secondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
            ForEach(points) { LineMark(x: .value("Frequency", $0.id), y: .value("Correction", $0.db)).foregroundStyle(Theme.headphones).lineStyle(StrokeStyle(lineWidth: 2)) }
        }
        .chartXScale(domain: 20...20_000, type: .log)
        .chartYScale(domain: low...high)
        .chartXAxis { AxisMarks(values: GraphScale.decades) { v in AxisGridLine().foregroundStyle(Theme.stroke); AxisValueLabel { if let f = v.as(Double.self) { Text(GraphScale.name(f)) } } } }
        .chartYAxis { AxisMarks(position: .leading) { v in AxisGridLine().foregroundStyle(Theme.stroke); AxisValueLabel { if let d = v.as(Double.self) { Text("\(Int(d)) dB") } } } }
        .accessibilityLabel("Correction curve for \(profile.name)")
    }
}

/// Editing is limited to the user's own copies; included profiles stay as published.
struct FilterEditor: View {
    @Binding var profile: HeadphoneProfile
    var body: some View {
        Panel(title: "Edit filters", trailing: { Button("Add Filter") { profile.filters.append(.init(kind: .peaking, frequency: 1000, gain: 0, q: 1)) }.buttonStyle(QuietButton()).disabled(profile.filters.count >= Int(ST_MAX_CORRECTION)) }) {
            HStack { TextField("Name", text: $profile.name).textFieldStyle(.roundedBorder).controlSize(.small); Text("Preamp").font(.label).foregroundStyle(Theme.secondary); NumberField(value: profile.preamp, range: -40...12, step: 0.5, label: "Preamp", format: Format.db) { profile.preamp = $0 } }
            ForEach(profile.filters.indices, id: \.self) { i in if i < profile.filters.count { row(i) } }
        }
    }
    private func row(_ i: Int) -> some View {
        let f = profile.filters[i]
        return HStack(spacing: 8) {
            Picker("Type", selection: Binding(get: { f.kind }, set: { profile.filters[i].kind = $0 })) { Text("Peak").tag(CorrectionFilter.Kind.peaking); Text("Low shelf").tag(CorrectionFilter.Kind.lowShelf); Text("High shelf").tag(CorrectionFilter.Kind.highShelf) }.labelsHidden().controlSize(.small).frame(width: 105)
            NumberField(value: f.frequency, range: 20...20_000, step: 10, width: 78, label: "Filter \(i + 1) frequency", format: Format.hz) { profile.filters[i].frequency = $0 }
            NumberField(value: f.gain, range: -30...30, step: 0.5, width: 72, label: "Filter \(i + 1) gain", format: Format.db) { profile.filters[i].gain = $0 }
            Text("Q").font(.caption11).foregroundStyle(Theme.tertiary)
            NumberField(value: f.q, range: 0.1...20, step: 0.1, width: 52, label: "Filter \(i + 1) Q", format: Format.q) { profile.filters[i].q = $0 }
            Spacer()
            Button { profile.filters.remove(at: i) } label: { Image(systemName: "minus.circle").foregroundStyle(Theme.secondary) }.buttonStyle(.plain).disabled(profile.filters.count == 1).accessibilityLabel("Remove filter \(i + 1)")
        }
    }
}
