import SoniqueCore
import SoniqueDSP
import SwiftUI

/// Presents the sheet for a `DocumentSheet` value.
struct DocumentSheetHost: View {
    @Bindable var model: DocumentModel
    let sheet: DocumentSheet

    var body: some View {
        switch sheet {
        case let .effect(id, mode):
            if let d = EffectRegistry.descriptor(id: id) {
                EffectSheetView(model: model, descriptor: d, mode: mode, initial: mode == .editRack ? editingParameters : nil)
            }
        case .labelEditor: LabelEditorSheet(model: model)
        case let .splitAtSilences(detach): SplitAtSilencesSheet(model: model, detach: detach)
        case .tempo: TempoSheet(model: model)
        case .projectRate: ProjectRateSheet(model: model)
        case let .analysisReport(id): AnalysisReportSheet(model: model, run: model.analysisRuns[id])
        case .resample: ResampleSheet(model: model)
        case .metadata: MetadataEditorSheet(model: model)
        case let .export(scope): ExportSheet(model: model, scope: scope)
        case .share: ExportSheet(model: model, scope: .project, share: true)
        case .exportMultiple: ExportMultipleSheet(model: model)
        case .timerRecord: TimerRecordSheet(model: model)
        case .latency: LatencySheet(model: model)
        case let .audioUnit(id): AudioUnitEditorSheet(model: model, instanceID: id)
        case let .rawImport(url): RawImportSheet(model: model, url: url)
        case .transcribe: TranscribeSheet(model: model)
        }
    }

    private var editingParameters: EffectParameters? {
        guard let (target, id) = model.editingRackEffect else { return nil }
        return model.rackEffects(target).first { $0.id == id }?.parameters
    }
}

extension DocumentModel {
    /// "Host, whole track" or "2 tracks, 0:12 to 0:40" (S-26).
    var silenceTargetDescription: String {
        let tracks = selectedAudioTracks.isEmpty ? project.audioTracks : selectedAudioTracks
        let names = tracks.count == 1 ? tracks[0].name : "\(tracks.count) tracks"
        if selection.isCursor { return "\(names), \(tracks.count == 1 ? "whole track" : "whole tracks")" }
        let f = timeline.timeFormat, c = timeContext
        return "\(names), \(f.format(selection.start, context: c)) to \(f.format(selection.end, context: c))"
    }
}

struct SplitAtSilencesSheet: View {
    @Bindable var model: DocumentModel
    let detach: Bool
    @State private var threshold = -40.0
    @State private var minDuration = 0.5
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NoirSheet(detach ? "Remove Silences" : "Split at Silences", systemImage: "waveform.badge.minus", width: .small,
                  primaryTitle: detach ? "Remove Silences" : "Split", primaryDisabledReason: model.project.audioTracks.contains(where: { !$0.clips.isEmpty }) ? nil : "Add some audio first.",
                  primary: {
                      model.splitAtSilences(thresholdDB: threshold, minDuration: minDuration, detach: detach)
                      dismiss()
                  }) {
            NoirSection("Applies to", footer: "You can undo this.") {
                Text(model.silenceTargetDescription).font(.body).foregroundStyle(Noir.ink)
            }
            NoirSection("Silence", footer: detach ? "Silent stretches are removed, leaving separate clips." : "Clips are split in the middle of each silence.") {
                NoirRow("Quieter than") {
                    HStack(spacing: 8) {
                        FineSlider("Quieter than", value: $threshold, range: -80...(-10), logarithmic: false, step: 1).frame(width: 140)
                        Text("\(Int(threshold)) dB".replacingOccurrences(of: "-", with: "−")).font(Noir.label(11)).frame(width: 52, alignment: .trailing)
                    }
                }
                NoirRow("For at least") {
                    HStack(spacing: 8) {
                        FineSlider("For at least", value: $minDuration, range: 0.05...5, logarithmic: true, step: nil).frame(width: 140)
                        Text(String(format: "%.2f s", minDuration)).font(Noir.label(11)).frame(width: 52, alignment: .trailing)
                    }
                }
            }
        }
    }
}

struct TempoSheet: View {
    @Bindable var model: DocumentModel
    @State private var tempo: Double
    @State private var upper: Int
    @State private var lower: Int
    @Environment(\.dismiss) private var dismiss

    init(model: DocumentModel) {
        self.model = model
        _tempo = State(initialValue: model.project.tempo)
        _upper = State(initialValue: model.project.timeSignature.upper)
        _lower = State(initialValue: model.project.timeSignature.lower)
    }

    var body: some View {
        NoirSheet("Tempo and Time Signature", systemImage: "metronome", width: .small, primaryTitle: "Apply", primary: {
            model.edit("Change Tempo") { p, _ in
                p.tempo = tempo
                p.timeSignature = TimeSignature(upper, lower)
            }
            dismiss()
        }) {
            NoirSection(footer: "Used by the bars and beats time format, the grid and the metronome.") {
                NoirRow("Tempo") { NoirNumberField("Tempo", value: $tempo, in: 20...400, unit: "BPM", fractionDigits: 2) }
                NoirRow("Time signature") {
                    HStack(spacing: 6) {
                        NoirPopup("Beats per bar", selection: $upper, maxWidth: 70) { ForEach(1...16, id: \.self) { Text("\($0)").tag($0) } }
                        Text("/").foregroundStyle(Noir.ink2)
                        NoirPopup("Beat unit", selection: $lower, maxWidth: 70) { ForEach([2, 4, 8, 16], id: \.self) { Text("\($0)").tag($0) } }
                    }
                }
            }
        }
    }
}

struct ProjectRateSheet: View {
    @Bindable var model: DocumentModel
    @State private var rate: Double
    @Environment(\.dismiss) private var dismiss

    init(model: DocumentModel) {
        self.model = model
        _rate = State(initialValue: model.project.sampleRate)
    }

    var body: some View {
        NoirSheet("Project Sample Rate", systemImage: "waveform", width: .small, primaryTitle: "Apply", primary: {
            model.setProjectRate(rate)
            dismiss()
        }) {
            NoirSection(footer: "Existing clips keep their own rate and are converted as they play. Use Tracks ▸ Resample to convert audio permanently.") {
                NoirPicker("Sample rate", selection: $rate) {
                    ForEach(ProjectRates.all, id: \.self) { Text(ProjectRates.label($0)).tag($0) }
                }
            }
        }
    }
}
