import Foundation

extension Edit {
    /// Paste (⌘V), Audacity 4 semantics: replaces a non-empty selection, pastes at the cursor
    /// into the selected tracks in order, creates tracks as needed, adapts mono/stereo, and
    /// (when `pasteInserts`) pushes later material right.
    public static func paste(_ project: inout Project, _ selection: inout Selection, clipboard: Clipboard, behavior: EditBehavior) throws {
        guard !clipboard.isEmpty else { throw EditError.invalidOperation("The clipboard is empty.") }
        let at = selection.start
        // Destination tracks: selected tracks in display order, matched by kind.
        var targets = project.tracks.indices.filter { selection.trackIDs.contains(project.tracks[$0].id) && !project.tracks[$0].isLocked }
        if targets.isEmpty, selection.trackIDs.isEmpty, let first = project.tracks.indices.first(where: { project.tracks[$0].kind == .audio && !project.tracks[$0].isLocked }), clipboard.items.count == 1 {
            targets = [first]
        }
        var used = Set<Int>()
        var destinations = [(item: Clipboard.Item, index: Int)]()
        for item in clipboard.items {
            var dest = targets.first {
                !used.contains($0) && project.tracks[$0].kind == item.kind
                    && (item.kind != .audio || project.tracks[$0].channelCount >= item.channelCount)
            }
            if dest == nil {
                var t = item.kind == .label ? Track.labels(name: item.name) : Track.audio(name: item.name, channels: item.channelCount, color: .automatic(index: project.tracks.count))
                t.clips = []
                project.tracks.append(t)
                dest = project.tracks.count - 1
            }
            guard let di = dest else { continue }
            used.insert(di)
            destinations.append((item, di))
        }
        // Resolve all destinations before replacing any audio. Shared sync-lock companions
        // must be deleted/shifted just once, before any new clips are inserted.
        let pastedIDs = Set(destinations.map { project.tracks[$0.index].id })
        let targetSelection = Selection(start: selection.start, end: selection.end, trackIDs: pastedIDs)
        let affected = affectedTracks(project, targetSelection, behavior)
        if !selection.isCursor {
            deleteRange(&project, range: selection.range, trackIndices: affected, ripple: behavior.pasteInserts ? .track : behavior.ripple)
        }
        if behavior.pasteInserts {
            insertTime(&project, at: at, duration: clipboard.duration, trackIndices: affected)
        }
        for (item, di) in destinations {
            switch item.kind {
            case .audio:
                let n = project.tracks[di].channelCount
                for c in item.clips {
                    var nc = c.withChannelCount(n).shifted(by: at)
                    nc.id = UUID()
                    project.tracks[di].clips.append(nc)
                }
            case .label:
                for l in item.labels {
                    project.tracks[di].labels.append(Label(start: l.start + at, end: l.end + at, text: l.text))
                }
                project.tracks[di].labels.sort { $0.start < $1.start }
            case .time:
                break
            }
        }
        selection.setRange(at, at + clipboard.duration)
        selection.trackIDs = pastedIDs
    }

    /// Paste New: pastes into brand-new tracks at the cursor.
    public static func pasteNew(_ project: inout Project, _ selection: inout Selection, clipboard: Clipboard) throws {
        guard !clipboard.isEmpty else { throw EditError.invalidOperation("The clipboard is empty.") }
        let at = selection.start
        var ids = Set<TrackID>()
        for item in clipboard.items {
            var t = item.kind == .label ? Track.labels(name: item.name) : Track.audio(name: item.name, channels: item.channelCount, color: .automatic(index: project.tracks.count))
            t.clips = item.clips.map { c in
                var nc = c.shifted(by: at)
                nc.id = UUID()
                return nc
            }
            t.labels = item.labels.map { Label(start: $0.start + at, end: $0.end + at, text: $0.text) }
            project.tracks.append(t)
            ids.insert(t.id)
        }
        selection.setRange(at, at + clipboard.duration)
        selection.trackIDs = ids
    }

    /// Insert and preserve sync (⌃⇧V): pastes into the selected tracks and inserts the same
    /// amount of time into every other track so everything stays aligned.
    public static func insertPreservingSync(_ project: inout Project, _ selection: inout Selection, clipboard: Clipboard, behavior: EditBehavior) throws {
        var b = behavior
        b.pasteInserts = true
        b.syncLock = false
        let at = selection.start
        // This command inserts at the beginning of the selection, without replacing it.
        selection.setCursor(at)
        try paste(&project, &selection, clipboard: clipboard, behavior: b)
        let others = project.tracks.indices.filter { !selection.trackIDs.contains(project.tracks[$0].id) }
        insertTime(&project, at: at, duration: clipboard.duration, trackIndices: others)
    }

    /// Places audio clips (e.g. from an imported file) into a track at `time`.
    public static func place(_ clips: [Clip], in project: inout Project, trackIndex: Int, at time: Double, insert: Bool) {
        guard project.tracks.indices.contains(trackIndex), !project.tracks[trackIndex].isLocked else { return }
        let duration = (clips.map(\.end).max() ?? 0) - (clips.map(\.start).min() ?? 0)
        if insert { insertTime(&project, at: time, duration: duration, trackIndices: [trackIndex]) }
        let offset = time - (clips.map(\.start).min() ?? 0)
        let n = project.tracks[trackIndex].channelCount
        for c in clips { project.tracks[trackIndex].clips.append(c.withChannelCount(n).shifted(by: offset)) }
    }
}
