import SoniqueCore
import SwiftUI

/// Items of a track's "…" and context menus.
struct TrackMenu: View {
    @Bindable var model: DocumentModel
    let track: Track

    var body: some View {
        let editable = !model.blocksEditing
        // In the order people need them (T-20).
        Button("Rename") { model.renamingTrackID = track.id }.disabled(!editable)
        Button("Color…") { model.colorPickerTrackID = track.id }.disabled(!editable)
        Button(CommandRegistry.title("tracks.duplicate")) { model.edit(CommandRegistry.title("tracks.duplicate")) { p, _ in Edit.duplicateTracks(&p, ids: [track.id]) } }
            .disabled(!editable)
        Button("Move Up") { model.edit("Move Track") { p, _ in Edit.moveTracks(&p, ids: [track.id], .up) } }.disabled(isFirst || !editable)
        Button("Move Down") { model.edit("Move Track") { p, _ in Edit.moveTracks(&p, ids: [track.id], .down) } }.disabled(isLast || !editable)
        Toggle("Lock", isOn: Binding(get: { track.isLocked }, set: { v in model.setTrackFlag(track.id) { $0.isLocked = v } }))
        Button(CommandRegistry.title("tracks.remove"), role: .destructive) { confirmRemove() }
            .disabled(!editable || model.removeTracksUnavailableReason([track.id]) != nil)
            .help(model.removeTracksUnavailableReason([track.id]) ?? "")
        NoirMenuSeparator()
        if track.kind == .audio {
            Button("Record Here") { model.setRecordTarget(track.id); model.record() }
                .disabled(model.recordDisabledReason != nil || model.blocksEditing)
            Toggle(CommandRegistry.title("transport.monitor"), isOn: Binding(get: { track.isMonitoring }, set: { _ in model.toggleMonitor(track.id) }))
            Button(CommandRegistry.title("tracks.transcribe")) { model.selectTrackOnly(track.id, extend: false); model.sheet = .transcribe }
                .disabled(!editable || track.clips.isEmpty)
        }
        if track.kind == .label {
            Button(CommandRegistry.title("edit.editLabels")) { model.sheet = .labelEditor }.disabled(!editable)
            Button(CommandRegistry.title("file.importLabels")) { model.showImportPanel(kind: .labels) }.disabled(!editable)
            Button(CommandRegistry.title("file.exportLabels")) { model.exportLabelsPanel() }.disabled(track.labels.isEmpty)
        }
        NoirMenuSeparator()
        Menu("Display") {
            if track.kind == .audio {
                Picker("Show", selection: viewBinding(\.mode)) {
                    Text("Waveform").tag(TrackViewMode.waveform)
                    Text("Spectrogram").tag(TrackViewMode.spectrogram)
                    Text(CommandRegistry.title("view.trackView.multiview")).tag(TrackViewMode.multiview)
                }
                NoirMenuSeparator()
            }
            Button("Small") { setHeight(64) }
            Button("Medium") { setHeight(132) }
            Button("Large") { setHeight(256) }
            Button("Fit to Window") { model.restoreAutoTrackHeights() }.disabled(model.project.viewState.autoTrackHeights)
            if track.kind == .audio {
                NoirMenuSeparator()
                Picker("Waveform Scale", selection: viewBinding(\.waveformScale)) {
                    Text("Linear").tag(WaveformScale.linear)
                    Text("Decibels").tag(WaveformScale.decibels)
                }
                Toggle("Show Average Level", isOn: viewBinding(\.showRMS))
                Button("Reset Vertical Zoom") { model.setTrackFlag(track.id) { $0.view.verticalZoom = 1 } }
            }
        }
        if track.kind == .audio {
            Menu("Advanced") {
                if track.channelCount == 2 {
                    Button(CommandRegistry.title("tracks.splitStereoMono")) { model.selectTrackOnly(track.id, extend: false); model.splitStereo(panned: false) }
                    Button(CommandRegistry.title("tracks.splitStereo")) { model.selectTrackOnly(track.id, extend: false); model.splitStereo(panned: true) }
                    Button(CommandRegistry.title("tracks.swapChannels")) { model.edit(CommandRegistry.title("tracks.swapChannels")) { p, _ in Edit.swapChannels(&p, id: track.id) } }
                }
                if track.channelCount == 1, let next = nextMonoTrack {
                    Button("Make Stereo with “\(next.name)”") {
                        model.edit(CommandRegistry.title("tracks.makeStereo")) { p, _ in try Edit.makeStereo(&p, leftID: track.id, rightID: next.id) }
                    }
                }
                Button(CommandRegistry.title("tracks.resample")) { model.selectTrackOnly(track.id, extend: false); model.sheet = .resample }
                NoirMenuSeparator()
                Picker("Sample Display", selection: viewBinding(\.sampleDisplay)) {
                    Text("Stems").tag(SampleDisplay.stemPlot)
                    Text("Joined Dots").tag(SampleDisplay.connectDots)
                }
                Picker("Clip Style", selection: viewBinding(\.clipStyle)) {
                    ForEach(ClipStyle.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                Toggle("Half Wave", isOn: viewBinding(\.halfWave))
            }
            .disabled(!editable)
        }
    }

    private func setHeight(_ h: Double) {
        model.freezeAutoTrackHeights()
        model.setTrackFlag(track.id) { $0.height = h; $0.isCollapsed = false }
    }

    private var isFirst: Bool { model.project.tracks.first?.id == track.id }
    private var isLast: Bool { model.project.tracks.last?.id == track.id }

    /// One rule for removing a track everywhere (C-27).
    private func confirmRemove() { model.removeTracks([track.id]) }

    private var nextMonoTrack: Track? {
        guard let i = model.project.trackIndex(id: track.id) else { return nil }
        return model.project.tracks.dropFirst(i + 1).first { $0.kind == .audio && $0.channelCount == 1 }
    }

    private func viewBinding<V: Hashable>(_ kp: WritableKeyPath<TrackViewSettings, V>) -> Binding<V> {
        Binding(get: { track.view[keyPath: kp] }, set: { v in model.setTrackFlag(track.id) { $0.view[keyPath: kp] = v } })
    }

}
