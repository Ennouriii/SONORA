//  SoundView.swift — the Sound page of the Studio: everything that shapes the sound, one part at a time.
import SwiftUI

struct SoundView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            Picker("Part of the sound", selection: $model.soundPage) { ForEach(SoundPage.allCases) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().frame(width: 480).padding(.top, 14).padding(.bottom, 2)
            switch model.soundPage {
            case .equalizer: EqualizerView()
            case .effects: EffectsView()
            case .spatial: SpatialView()
            case .levels: LevelsView()
            case .presets: PresetsView()
            }
        }
    }
}
