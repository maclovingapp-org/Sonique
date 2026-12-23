import SwiftUI

/// Chooses the view for a panel kind.
struct PanelContent: View {
    @Bindable var model: DocumentModel
    let panel: PanelKind

    var body: some View {
        switch panel {
        case .history: HistoryPanel(model: model)
        case .labels: LabelsPanel(model: model)
        case .inspector: InspectorPanel(model: model)
        case .effectsRack: EffectsRackPanel(model: model)
        case .mixer: MixerPanel(model: model)
        case .analysis: AnalysisPanel(model: model)
        case .loudness: LoudnessPanel(model: model)
        case .macros: MacrosPanel(model: model)
        case .scriptConsole: ScriptConsolePanel(model: model)
        case .playAtSpeed: PlayAtSpeedPanel(model: model)
        case .karaoke: KaraokePanel(model: model)
        case .meters: MetersPanel(model: model)
        case .contrast: ContrastPanel(model: model)
        case .plotSpectrum: PlotSpectrumPanel(model: model)
        case .noiseProfile: NoiseProfilePanel(model: model)
        }
    }
}
