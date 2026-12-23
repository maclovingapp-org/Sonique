import SoniqueCore
import SwiftUI

extension DocumentModel {
    /// Clicking a marker in the Markers panel (P-33): the playhead goes to it, and a range marker selects its
    /// span on every audio track, so Delete, Split or an effect act on that audio next.
    public func goToMarker(_ id: LabelID) {
        guard let (ti, li) = project.locate(label: id) else { return }
        let l = project.tracks[ti].labels[li]
        if l.isPoint {
            select { _, s in s.setCursor(l.start); s.clipIDs = []; s.labelIDs = [] }
        } else {
            select { p, s in
                s.setRange(l.start, l.end)
                s.trackIDs = Set(p.audioTracks.map(\.id))
                s.clipIDs = []
                s.labelIDs = []
            }
        }
        setPlayhead(l.start)
    }

    /// The marker row the Markers panel highlights, derived from the timeline (P-34): a selected marker, a
    /// range marker whose span is the time selection, or a point marker at the playhead.
    public func isCurrentMarker(_ l: MarkerLabel) -> Bool {
        if selection.labelIDs.contains(l.id) { return true }
        if !selection.labelIDs.isEmpty { return false }
        if l.isPoint { return selection.isCursor && abs(playheadPosition - l.start) < 1e-6 }
        return !selection.isCursor && abs(selection.start - l.start) < 1e-6 && abs(selection.end - l.end) < 1e-6
    }

    public func deleteMarkers(_ ids: Set<LabelID>) {
        guard !ids.isEmpty else { return }
        edit(ids.count == 1 ? "Delete Marker" : "Delete Markers") { p, s in
            Edit.deleteLabels(&p, ids: ids)
            s.labelIDs.subtract(ids)
        }
    }

    /// Selects a marker as an object and shows it in the Inspector to type its times.
    public func inspectMarker(_ id: LabelID) {
        select { p, s in
            s.labelIDs = [id]
            s.clipIDs = []
            if let (ti, li) = p.locate(label: id) { s.setCursor(p.tracks[ti].labels[li].start) }
        }
        panels.show(.inspector)
    }
}

/// Every marker as a row (also used inside the Marker Editor sheet): the text and its time as plain text
/// (P-36). Click goes there and selects its audio; double-click or Return renames; arrow keys move; Delete
/// deletes, but never while a name is being typed (P-35).
struct LabelsTable: View {
    @Bindable var model: DocumentModel
    var filter: String = ""
    var matchCase = false
    @State private var renaming: LabelID?
    @State private var hover: LabelID?
    @FocusState private var listFocused: Bool

    struct Row: Identifiable {
        let id: LabelID
        let label: MarkerLabel
        let trackName: String
    }

    var rows: [Row] {
        model.project.tracks.filter { $0.kind == .label }.flatMap { t in
            t.labels.map { Row(id: $0.id, label: $0, trackName: t.name) }
        }
        .filter { r in
            guard !filter.isEmpty else { return true }
            return matchCase ? r.label.text.contains(filter) : r.label.text.localizedCaseInsensitiveContains(filter)
        }
        .sorted { $0.label.start < $1.label.start }
    }

    var body: some View {
        let all = rows
        if all.isEmpty {
            NoirEmptyState(filter.isEmpty ? "No markers yet." : "No marker matches “\(filter)”.", systemImage: "flag")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(all) { r in row(r, all: all).id(r.id) }
                    }
                    .padding(6)
                }
                .focusable()
                .focused($listFocused)
                .focusEffectDisabled()
                .onKeyPress(.downArrow) { guard renaming == nil else { return .ignored }; move(1, all, proxy); return .handled }
                .onKeyPress(.upArrow) { guard renaming == nil else { return .ignored }; move(-1, all, proxy); return .handled }
                .onKeyPress(.return) {
                    guard renaming == nil, let r = all.first(where: { model.isCurrentMarker($0.label) }) else { return .ignored }
                    renaming = r.id
                    return .handled
                }
                .onKeyPress(keys: [.delete, .deleteForward]) { _ in
                    // Only the list itself: never while a name is being typed (P-35).
                    guard renaming == nil else { return .ignored }
                    let ids = Set(all.filter { model.isCurrentMarker($0.label) }.map(\.id))
                    guard !ids.isEmpty else { return .ignored }
                    model.deleteMarkers(ids)
                    return .handled
                }
            }
        }
    }

    private func row(_ r: Row, all: [Row]) -> some View {
        let fmt = model.timeline.timeFormat, ctx = model.timeContext
        let name = r.label.text.isEmpty ? "Untitled marker" : r.label.text
        let time = r.label.isPoint ? fmt.format(r.label.start, context: ctx)
            : "\(fmt.format(r.label.start, context: ctx)) – \(fmt.format(r.label.end, context: ctx))"
        return NoirListRow(isSelected: model.isCurrentMarker(r.label)) {
            HStack(spacing: 8) {
                Image(systemName: "flag.fill").font(.system(size: 9)).foregroundStyle(Noir.ink2)
                VStack(alignment: .leading, spacing: 2) {
                    if renaming == r.id {
                        CommitTextField(label: "Marker name", text: r.label.text, autofocus: true, onEnd: { renaming = nil; listFocused = true }) { model.renameLabel(r.id, $0) }
                            .textFieldStyle(.plain)
                    } else {
                        Text(r.label.text.isEmpty ? "Untitled marker" : r.label.text)
                            .foregroundStyle(r.label.text.isEmpty ? Noir.ink2 : Noir.ink).lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        Text(time).font(Noir.label(10.5)).foregroundStyle(Noir.ink2).lineLimit(1)
                        if model.project.tracks.filter({ $0.kind == .label }).count > 1 {
                            Text(r.trackName).noirCaption(9.5).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 4)
                Button { model.goToMarker(r.id); model.play() } label: { Image(systemName: "play.fill") }
                    .buttonStyle(NoirTrayKeyStyle(width: 24, height: 24))
                    .opacity(hover == r.id ? 1 : 0)
                    .help("Play from \(name)")
                    .accessibilityLabel("Play from \(r.label.text)")
            }
        }
        .contentShape(Rectangle())
        .onHover { h in hover = h ? r.id : (hover == r.id ? nil : hover) }
        .onTapGesture(count: 2) { renaming = r.id }
        .onTapGesture { renaming = nil; listFocused = true; model.goToMarker(r.id) }
        .contextMenu {
            Button("Rename") { renaming = r.id }
            Button("Play from Here") { model.goToMarker(r.id); model.play() }
            Button("Edit Times in Inspector") { model.inspectMarker(r.id) }
            NoirMenuSeparator()
            Button("Delete Marker", role: .destructive) { model.deleteMarkers([r.id]) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text("\(name), \(time)"))
        .accessibilityHint("Goes to this marker")
        .accessibilityAction { model.goToMarker(r.id) }
        .accessibilityAction(named: "Rename") { renaming = r.id }
        .accessibilityAction(named: "Play from Here") { model.goToMarker(r.id); model.play() }
    }

    private func move(_ d: Int, _ all: [Row], _ proxy: ScrollViewProxy) {
        let i = all.firstIndex { model.isCurrentMarker($0.label) } ?? (d > 0 ? -1 : all.count)
        let n = min(max(i + d, 0), all.count - 1)
        model.goToMarker(all[n].id)
        proxy.scrollTo(all[n].id)
    }
}

/// The Markers panel: search and the list. Add Marker and Export Markers are in its header (P-36).
struct LabelsPanel: View {
    @Bindable var model: DocumentModel

    var body: some View {
        VStack(spacing: 0) {
            if model.project.tracks.contains(where: { $0.kind == .label && !$0.labels.isEmpty }) {
                NoirSearchField("Search markers", text: Bindable(model.panelState).markerSearch)
                    .padding(.horizontal, PanelHeader.padding)
                    .padding(.vertical, 8)
                LabelsTable(model: model, filter: model.panelState.markerSearch)
            } else {
                NoirEmptyState("Add a marker to find a moment again, or to mark chapters.", systemImage: "flag") {
                    Button(CommandRegistry.title("edit.addLabelAtPlayback")) { model.addMarker() }.buttonStyle(.noir)
                }
            }
        }
    }
}
