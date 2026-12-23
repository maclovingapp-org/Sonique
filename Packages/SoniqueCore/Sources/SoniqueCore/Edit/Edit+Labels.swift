import Foundation

extension Edit {
    /// Index of the label track new labels go into: first selected label track, else the first
    /// label track, else a new "Labels" track inserted below the last selected track.
    public static func labelTrackIndex(_ project: inout Project, _ selection: Selection, create: Bool = true) -> Int? {
        if let i = project.tracks.indices.first(where: { project.tracks[$0].kind == .label && !project.tracks[$0].isLocked && selection.trackIDs.contains(project.tracks[$0].id) }) { return i }
        if let i = project.tracks.indices.first(where: { project.tracks[$0].kind == .label && !project.tracks[$0].isLocked }) { return i }
        guard create else { return nil }
        let after = project.tracks.indices.last { selection.trackIDs.contains(project.tracks[$0].id) } ?? (project.tracks.count - 1)
        project.tracks.insert(.labels(), at: min(after + 1, project.tracks.count))
        return min(after + 1, project.tracks.count - 1)
    }

    /// Add Label at Selection (⌘B) / at a time (⌘M). Returns the new label's id.
    @discardableResult
    public static func addLabel(_ project: inout Project, _ selection: inout Selection, start: Double, end: Double? = nil, text: String = "") -> LabelID? {
        guard let ti = labelTrackIndex(&project, selection) else { return nil }
        let l = Label(start: start, end: end, text: text)
        project.tracks[ti].labels.append(l)
        project.tracks[ti].labels.sort { $0.start < $1.start }
        selection.labelIDs = [l.id]
        return l.id
    }

    /// Adds analyzer/imported labels (times relative to `offset`) to a label track named `trackName`.
    @discardableResult
    public static func addLabels(_ project: inout Project, _ labels: [(start: Double, end: Double, text: String)], offset: Double, trackName: String) -> TrackID {
        var t: Track
        let idx = project.tracks.firstIndex { $0.kind == .label && $0.name == trackName && !$0.isLocked }
        if let idx { t = project.tracks[idx] } else { t = .labels(name: trackName) }
        for l in labels { t.labels.append(Label(start: l.start + offset, end: l.end + offset, text: l.text)) }
        t.labels.sort { $0.start < $1.start }
        if let idx { project.tracks[idx] = t } else { project.tracks.append(t) }
        return t.id
    }

    public static func updateLabel(_ project: inout Project, id: LabelID, _ body: (inout Label) -> Void) {
        guard let (ti, li) = project.locate(label: id), !project.tracks[ti].isLocked else { return }
        body(&project.tracks[ti].labels[li])
        let l = project.tracks[ti].labels[li]
        project.tracks[ti].labels[li].start = max(0, min(l.start, l.end))
        project.tracks[ti].labels[li].end = max(0, max(l.start, l.end))
        project.tracks[ti].labels.sort { $0.start < $1.start }
    }

    public static func deleteLabels(_ project: inout Project, ids: Set<LabelID>) {
        for ti in project.tracks.indices where project.tracks[ti].kind == .label && !project.tracks[ti].isLocked {
            project.tracks[ti].labels.removeAll { ids.contains($0.id) }
        }
    }

    /// Regions of labels (in selected label tracks, or all label tracks) that overlap the selection.
    public static func labeledRegions(_ project: Project, _ selection: Selection) -> [TimeRange] {
        let tracks = project.tracks.filter { $0.kind == .label && (selection.trackIDs.isEmpty || selection.trackIDs.contains($0.id)) }
        let src = tracks.isEmpty ? project.tracks.filter { $0.kind == .label } : tracks
        var ranges = [TimeRange]()
        for t in src {
            for l in t.labels where !l.isPoint {
                let r = TimeRange(l.start, l.end)
                if selection.isCursor || r.overlaps(selection.range) { ranges.append(r) }
            }
        }
        return ranges.sorted { $0.start < $1.start }
    }

    /// The Edit ▸ Labels ▸ "… Labeled Audio" operations.
    public enum LabeledAudioOperation: String, CaseIterable, Sendable {
        case cut = "Cut", delete = "Delete", splitCut = "Split Cut", splitDelete = "Split Delete"
        case silence = "Silence Audio", copy = "Copy", split = "Split", join = "Join", disjoin = "Detach at Labels"
    }

    /// Applies `op` to every labeled region in the audio tracks of the selection.
    /// Regions are processed right-to-left so ripple edits don't move later regions.
    public static func labeledAudio(_ project: inout Project, _ selection: inout Selection, op: LabeledAudioOperation, behavior: EditBehavior) throws -> Clipboard? {
        let regions = labeledRegions(project, selection)
        guard !regions.isEmpty else { throw EditError.invalidOperation("There are no range markers in the selection.") }
        var audioSel = selection
        audioSel.trackIDs = Set(project.tracks.filter { $0.kind == .audio && (selection.trackIDs.isEmpty || selection.trackIDs.contains($0.id)) }.map(\.id))
        if audioSel.trackIDs.isEmpty { audioSel.trackIDs = Set(project.audioTracks.map(\.id)) }
        var b = behavior
        b.syncLock = false
        if op == .copy {
            var items = [Clipboard.Item]()
            var offset = 0.0
            for r in regions {
                var s = audioSel
                s.setRange(r.start, r.end)
                let c = try copy(project, s, behavior: b)
                for (i, it) in c.items.enumerated() {
                    let shifted = it.clips.map { $0.shifted(by: offset) }
                    if i < items.count { items[i].clips += shifted } else { items.append(.init(kind: it.kind, name: it.name, channelCount: it.channelCount, clips: shifted, labels: [])) }
                }
                offset += r.duration
            }
            return Clipboard(items: items, duration: offset)
        }
        var collected: Clipboard?
        for r in regions.reversed() {
            var s = audioSel
            s.setRange(r.start, r.end)
            switch op {
            case .cut: collected = try cut(&project, &s, behavior: b)
            case .delete: try delete(&project, &s, behavior: b)
            case .splitCut: collected = try splitCut(&project, &s, behavior: b)
            case .splitDelete: try splitDelete(&project, &s, behavior: b)
            case .silence: try silence(&project, s, behavior: b)
            case .split: split(&project, s, behavior: b)
            case .join: try join(&project, s, behavior: b)
            case .disjoin:
                split(&project, s, behavior: b)
            case .copy: break
            }
        }
        return collected
    }
}
