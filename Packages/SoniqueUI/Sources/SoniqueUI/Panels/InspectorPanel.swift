import SoniqueCore
import SwiftUI

extension DocumentModel {
    /// Inspector ▸ Selection: types exact times. Start keeps the end (unless it passes it), End keeps the
    /// start, Length keeps the start. With no time selection, Start moves the playhead and End or Length
    /// select from the playhead. A selection with no tracks covers every audio track.
    public func setTimeSelection(start: Double? = nil, end: Double? = nil, length: Double? = nil) {
        let s0 = selection
        if s0.isCursor, let start, end == nil, length == nil {
            setPlayhead(max(0, start))
            return
        }
        var a = start ?? s0.start, b = s0.isCursor ? s0.start : s0.end
        if let end { b = end }
        if let length { b = a + max(length, 0) }
        if start != nil, end == nil, length == nil, a > b { b = a + (s0.end - s0.start) }
        a = max(0, a)
        b = max(0, b)
        select { p, s in
            s.setRange(min(a, b), max(a, b))
            if s.trackIDs.isEmpty { s.trackIDs = Set(p.audioTracks.map(\.id)) }
        }
        setPlayhead(min(a, b), reveal: false)
    }

    /// The clip the Inspector shows (P-27): the selected clip, else the one clip a time selection or the
    /// playhead is over on the selected tracks, when there is exactly one.
    public var inspectedClipID: ClipID? {
        if let id = selection.clipIDs.first { return id }
        let tracks = project.tracks.filter { $0.kind == .audio && selection.trackIDs.contains($0.id) }
        let r = selection.isCursor ? TimeRange(playheadPosition, playheadPosition) : selection.range
        let hits = tracks.flatMap { t in
            t.clips.filter { c in r.duration > 0 ? (c.start <= r.start + 1e-9 && c.end >= r.end - 1e-9) : (c.start <= r.start && c.end > r.start) }
        }
        return hits.count == 1 ? hits[0].id : nil
    }
}

/// Properties of what is selected (P-27, P-28): a note when several things are selected, the Selection
/// (exact times, typed), then the clip, marker or track, and the project only when nothing is selected.
/// Fields commit on Return and when they lose focus, and Esc reverts.
struct InspectorPanel: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let sel = model.selection
        let nothingSelected = sel.isCursor && sel.clipIDs.isEmpty && sel.labelIDs.isEmpty
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if selectionCount > 1 {
                    NoirNote(verbatim: "\(selectionCount) \(selectionNoun) are selected. The first is shown.")
                }
                SelectionInspector(model: model)
                if let id = model.inspectedClipID, let (ti, ci) = model.project.locate(clip: id) {
                    let clip = model.project.tracks[ti].clips[ci]
                    ClipInspector(model: model, clip: clip, track: model.project.tracks[ti]).id(clip.id)
                } else if let id = sel.labelIDs.first, let (ti, li) = model.project.locate(label: id) {
                    let label = model.project.tracks[ti].labels[li]
                    LabelInspector(model: model, label: label).id(label.id)
                } else if let t = model.project.tracks.first(where: { sel.trackIDs.contains($0.id) }) {
                    TrackInspector(model: model, track: t).id(t.id)
                }
                if nothingSelected {
                    if sel.trackIDs.isEmpty {
                        Text("Select audio, a clip, a marker or a track to see its settings here.")
                            .font(Noir.detailFont).foregroundStyle(Noir.ink2)
                    }
                    ProjectInspector(model: model)
                }
            }
            .padding(12)
        }
    }

    private var selectionCount: Int {
        let s = model.selection
        return s.clipIDs.count > 0 ? s.clipIDs.count : (s.labelIDs.count > 0 ? s.labelIDs.count : (s.isCursor ? s.trackIDs.count : 0))
    }

    private var selectionNoun: String {
        let s = model.selection
        return s.clipIDs.count > 0 ? "clips" : (s.labelIDs.count > 0 ? "markers" : "tracks")
    }
}

/// The time selection's start, end and length, typed in the project's time format (the LCD's line 3 opens
/// the Inspector here). With no time selection it shows the playhead.
struct SelectionInspector: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let s = model.selection
        let fmt = model.timeline.timeFormat, ctx = model.timeContext
        NoirSection("Selection") {
            if s.isCursor {
                NoirRow("Playhead") { TimeField(label: "Playhead", value: model.playheadPosition, format: fmt, context: ctx) { model.setTimeSelection(start: $0) }.frame(maxWidth: 150) }
                NoirRow("Select to") { TimeField(label: "Select from the playhead to", value: model.playheadPosition, format: fmt, context: ctx) { model.setTimeSelection(end: $0) }.frame(maxWidth: 150) }
            } else {
                NoirRow("Start") { TimeField(label: "Selection start", value: s.start, format: fmt, context: ctx) { model.setTimeSelection(start: $0) }.frame(maxWidth: 150) }
                NoirRow("End") { TimeField(label: "Selection end", value: s.end, format: fmt, context: ctx) { model.setTimeSelection(end: $0) }.frame(maxWidth: 150) }
                NoirRow("Length") { TimeField(label: "Selection length", value: s.duration, format: fmt, context: ctx) { model.setTimeSelection(length: $0) }.frame(maxWidth: 150) }
            }
        }
    }
}

/// A clip: the everyday settings first, then speed, pitch, fade shapes and the source under Advanced (P-29).
struct ClipInspector: View {
    @Bindable var model: DocumentModel
    let clip: Clip
    let track: Track

    var body: some View {
        let ctx = model.timeContext
        let fmt = model.timeline.timeFormat
        NoirSection("Clip") {
            NoirRow("Name") { CommitTextField(label: "Clip name", text: clip.name) { v in update("Rename Clip") { $0.name = v } }.frame(maxWidth: 160) }
            NoirPicker("Color", selection: Binding(get: { clip.color }, set: { v in update("Change Clip Color") { $0.color = v } })) {
                ForEach(ClipColor.allCases, id: \.self) { Text($0 == .track ? "Track color" : $0.rawValue.capitalized).tag($0) }
            }
            NoirRow("Start") { TimeField(label: "Clip start", value: clip.start, format: fmt, context: ctx) { t in update("Move Clip") { $0.start = t } }.frame(maxWidth: 150) }
            NoirRow("Length") { Text(fmt.format(clip.duration, context: ctx)).font(Noir.label(12)).foregroundStyle(Noir.ink2) }
            NoirRow("Volume") {
                NoirSlider("Clip volume", value: Binding(get: { clip.gainDB }, set: { v in
                    model.updateClip(clip.id, name: "Clip Volume", coalesce: true) { $0.gainDB = (v * 2).rounded() / 2 }
                }), in: -40...24, step: 0.5, defaultValue: 0, valueText: { StripLayout.db($0) })
                    .frame(maxWidth: 170)
            }
            NoirRow("Fade in") { NumberCommitField(label: "Fade in", value: clip.fadeIn.length, unit: "s") { v in update("Fade In") { $0.fadeIn.length = max(v, 0); $0.clampFades() } } }
            NoirRow("Fade out") { NumberCommitField(label: "Fade out", value: clip.fadeOut.length, unit: "s") { v in update("Fade Out") { $0.fadeOut.length = max(v, 0); $0.clampFades() } } }
            NoirRow("Volume curve", detailText: clip.envelope.points.isEmpty ? "Flat, shown on clips" : "\(clip.envelope.points.count) points, shown on clips") {
                HStack(spacing: 6) {
                    Button(model.timeline.showEnvelopes ? "Hide" : "Show") { model.timeline.showEnvelopes.toggle() }.buttonStyle(.noirCompact)
                    Button("Reset") { update("Reset Volume Curve") { $0.envelope.points = [] } }.buttonStyle(.noirCompact).disabled(clip.envelope.points.isEmpty)
                }
            }
            Toggle("Lock clip", isOn: Binding(get: { clip.isLocked }, set: { v in update(v ? "Lock Clip" : "Unlock Clip") { $0.isLocked = v } }))
        }
        NoirDisclosure("Advanced", isExpanded: Bindable(model.panelState).clipAdvancedOpen) {
            VStack(alignment: .leading, spacing: 14) {
                NoirSection("Speed and Pitch", footer: "Stretch changes the length and keeps the pitch. Speed changes both, like a tape. Pitch changes only the pitch, in semitones.") {
                    NoirRow("Stretch") { NumberCommitField(label: "Stretch", value: clip.stretch * 100, unit: "%") { v in update("Stretch Clip") { Edit.stretchClip(&$0, toDuration: $0.duration * (v / 100) / $0.stretch, anchorLeft: true) } } }
                    NoirRow("Speed") { NumberCommitField(label: "Speed", value: clip.speed * 100, unit: "%") { v in update("Change Clip Speed") { Edit.setClipSpeed(&$0, v / 100) } } }
                    NoirRow("Pitch") { NumberCommitField(label: "Pitch in semitones", value: (clip.pitchCents / 100 * 100).rounded() / 100, unit: "semitones") { v in update("Change Clip Pitch") { Edit.setClipPitch(&$0, cents: v * 100) } } }
                    if clip.needsRender(projectRate: model.project.sampleRate) {
                        let done = clip.hasValidCache(projectRate: model.project.sampleRate)
                        Label(done ? "Ready to play" : "Preparing to play", systemImage: done ? "checkmark.circle" : "hourglass").font(Noir.detailFont).foregroundStyle(Noir.ink2)
                    }
                }
                NoirSection("Fades") {
                    NoirPicker("Fade in shape", selection: Binding(get: { clip.fadeIn.shape }, set: { s in update("Fade In Shape") { $0.fadeIn.shape = s } })) { shapes }
                    NoirPicker("Fade out shape", selection: Binding(get: { clip.fadeOut.shape }, set: { s in update("Fade Out Shape") { $0.fadeOut.shape = s } })) { shapes }
                    Toggle("Blend where clips overlap", isOn: Binding(get: { clip.crossfadeOverlaps }, set: { v in update("Crossfade Overlaps") { $0.crossfadeOverlaps = v } }))
                }
                NoirSection("Source", footer: "Trimmed audio is kept and can be dragged back out from the clip's edges.") {
                    NoirRow("Sample rate") { Text(ProjectRates.label(clip.sampleRate)).font(Noir.label(11)).foregroundStyle(Noir.ink2) }
                    NoirRow("Channels") { Text(clip.channelCount == 2 ? "Stereo" : (clip.channelCount == 1 ? "Mono" : "\(clip.channelCount)")).foregroundStyle(Noir.ink2) }
                    NoirRow("Trimmed", detailText: String(format: "%.2f s at the start, %.2f s at the end", Double(clip.trimStart) / clip.sampleRate, Double(clip.trimEnd) / clip.sampleRate)) { EmptyView() }
                }
            }
        }
    }

    @ViewBuilder private var shapes: some View {
        ForEach(FadeShape.allCases, id: \.self) { Text($0.rawValue == "sCurve" ? "S-curve" : $0.rawValue.capitalized).tag($0) }
    }

    private func update(_ name: String, _ body: @escaping (inout Clip) -> Void) { model.updateClip(clip.id, name: name, body) }
}

struct LabelInspector: View {
    @Bindable var model: DocumentModel
    let label: MarkerLabel

    var body: some View {
        let ctx = model.timeContext
        let fmt = model.timeline.timeFormat
        NoirSection("Marker") {
            NoirRow("Text") { CommitTextField(label: "Marker text", text: label.text) { model.renameLabel(label.id, $0) }.frame(maxWidth: 170) }
            NoirRow("Start") {
                TimeField(label: "Marker start", value: label.start, format: fmt, context: ctx) { t in model.edit("Move Marker") { p, _ in Edit.updateLabel(&p, id: label.id) { l in let d = l.duration; l.start = t; l.end = t + d } } }
                    .frame(maxWidth: 150)
            }
            NoirRow("End") {
                TimeField(label: "Marker end", value: label.end, format: fmt, context: ctx) { t in model.edit("Resize Marker") { p, _ in Edit.updateLabel(&p, id: label.id) { $0.end = t } } }
                    .frame(maxWidth: 150)
            }
            NoirRow("Remove") {
                Button("Delete Marker") { model.edit("Delete Marker") { p, s in Edit.deleteLabels(&p, ids: [label.id]); s.labelIDs = [] } }.buttonStyle(.noirCompact)
            }
        }
    }
}

struct TrackInspector: View {
    @Bindable var model: DocumentModel
    let track: Track

    var body: some View {
        NoirSection("Track") {
            NoirRow("Name") { CommitTextField(label: "Track name", text: track.name) { v in model.updateTrack(track.id, name: "Rename Track") { $0.name = v } }.frame(maxWidth: 170) }
            NoirPicker("Color", selection: Binding(get: { track.color }, set: { v in model.updateTrack(track.id, name: "Change Track Color") { $0.color = v } })) {
                ForEach(TrackColor.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            if track.kind == .audio {
                NoirRow("Volume") {
                    NoirSlider("Track volume", value: Binding(get: { track.gainDB }, set: { v in model.updateTrack(track.id, name: "Change Volume", coalesce: true) { $0.gainDB = (v * 2).rounded() / 2 } }),
                               in: -60...12, step: 0.5, defaultValue: 0, valueText: { StripLayout.db($0) })
                        .frame(maxWidth: 170)
                }
                NoirRow("Pan") {
                    NoirSlider("Track pan", value: Binding(get: { track.pan }, set: { v in model.updateTrack(track.id, name: "Change Pan", coalesce: true) { $0.pan = abs(v) < 0.04 ? 0 : v } }),
                               in: -1...1, step: 0.01, defaultValue: 0, valueText: { TrackHeaderView.pan($0) })
                        .frame(maxWidth: 170)
                }
                NoirRow("Channels") { Text(track.channelCount == 2 ? "Stereo" : (track.channelCount == 1 ? "Mono" : "\(track.channelCount)")).foregroundStyle(Noir.ink2) }
                NoirRow("Records from") { Text(track.inputChannels.map { "Input \($0 + 1)" }.joined(separator: " and ")).foregroundStyle(Noir.ink2) }
                NoirRow("Clips") { Text("\(track.clips.count)").font(Noir.label(11)).foregroundStyle(Noir.ink2) }
            }
            if track.kind == .label { NoirRow("Markers") { Text("\(track.labels.count)").font(Noir.label(11)).foregroundStyle(Noir.ink2) } }
        }
    }
}

/// The project, in plain words (P-28): length, title and Edit Details; sample rate, format and tempo
/// under Advanced. Changing the sample rate asks first.
struct ProjectInspector: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let p = model.project
        let fmt = model.timeline.timeFormat, ctx = model.timeContext
        NoirSection("Project") {
            NoirRow("Length") { Text(fmt.format(p.duration, context: ctx)).font(Noir.label(11)).foregroundStyle(Noir.ink2) }
            NoirRow("Title", detailText: p.metadata.artist.isEmpty ? nil : p.metadata.artist) {
                Text(p.metadata.title.isEmpty ? "Untitled" : p.metadata.title).foregroundStyle(Noir.ink2).lineLimit(1)
            }
            NoirRow("Details") { Button("File Details…") { model.sheet = .metadata }.buttonStyle(.noirCompact) }
        }
        NoirDisclosure("Advanced", isExpanded: Bindable(model.panelState).projectAdvancedOpen) {
            NoirSection {
                NoirPicker("Sample rate", selection: Binding(get: { p.sampleRate }, set: { model.confirmProjectRate($0) })) {
                    ForEach(ProjectRates.all, id: \.self) { Text(ProjectRates.label($0)).tag($0) }
                }
                NoirRow("Format") { Text(p.sampleFormat.rawValue).font(Noir.label(11)).foregroundStyle(Noir.ink2) }
                NoirRow("Tempo", detailText: "\(p.timeSignature.upper)/\(p.timeSignature.lower) time") {
                    HStack(spacing: 6) {
                        NumberCommitField(label: "Tempo", value: p.tempo, unit: "BPM") { v in
                            model.edit("Change Tempo") { proj, _ in proj.tempo = min(max(v, 20), 400) }
                        }
                        Button("Time Signature…") { model.sheet = .tempo }.buttonStyle(.noirCompact)
                    }
                }
            }
        }
    }
}

extension DocumentModel {
    /// Inspector ▸ Project ▸ Sample rate: asks first, since it changes how the whole project plays (P-28).
    public func confirmProjectRate(_ rate: Double) {
        guard rate != project.sampleRate else { return }
        let ok = confirm(UserConfirmation(
            title: "Change the project's sample rate to \(ProjectRates.label(rate))?",
            message: "Clips keep their own sample rate and are converted as they play. You can undo this.",
            action: "Change Sample Rate"))
        if ok { setProjectRate(rate) }
    }
}

/// A text field that commits on Return or when it loses focus; Esc reverts. Empty text is never saved.
struct CommitTextField: View {
    let label: String
    let text: String
    /// Takes the keyboard when it appears (renaming in a list).
    var autofocus = false
    /// Called when editing ends (Return, Esc or focus loss).
    var onEnd: (() -> Void)?
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(label, text: $draft)
            .focused($focused)
            .onAppear {
                draft = text
                if autofocus { focused = true }
            }
            .onChange(of: text) { _, t in if !focused { draft = t } }
            .onSubmit { apply(); onEnd?() }
            .onChange(of: focused) { _, f in if !f { apply(); onEnd?() } }
            .onExitCommand { draft = text; focused = false; onEnd?() }
            .accessibilityLabel(label)
    }

    private func apply() {
        let v = draft.trimmingCharacters(in: .whitespaces)
        if !v.isEmpty, v != text { commit(v) } else { draft = text }
    }
}

/// A number with a unit that commits on Return or when it loses focus; Esc reverts.
struct NumberCommitField: View {
    let label: String
    let value: Double
    let unit: String
    let commit: (Double) -> Void
    @State private var draft = 0.0
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            TextField(label, value: $draft, format: .number.precision(.fractionLength(0...2)))
                .font(Noir.label(12))
                .multilineTextAlignment(.trailing)
                .frame(width: 76)
                .focused($focused)
                .onAppear { draft = value }
                .onChange(of: value) { _, v in if !focused { draft = v } }
                .onSubmit(apply)
                .onChange(of: focused) { _, f in if !f { apply() } }
                .onExitCommand { draft = value; focused = false }
                .accessibilityLabel(label)
            Text(unit).noirCaption().fixedSize()
        }
    }

    private func apply() { if abs(draft - value) > 1e-9 { commit(draft) } }
}
