import Foundation

/// Pure editing operations on the project model. Each function mutates `project`
/// (and sometimes `selection`) and is wrapped by `ProjectStore.perform` for undo.
public enum Edit {
    /// Tracks an edit applies to: selected tracks (or all when none selected and allowed),
    /// plus sync-locked companions when sync-lock is on.
    public static func affectedTracks(_ project: Project, _ selection: Selection, _ behavior: EditBehavior, kinds: Set<TrackKind> = [.audio, .label]) -> [Int] {
        var ids = selection.trackIDs
        if ids.isEmpty && behavior.selectAllIfNoneSelected { ids = Set(project.tracks.map(\.id)) }
        if behavior.syncLock {
            if project.tracks.contains(where: { $0.syncLockGroup != nil }) {
                for id in ids { ids.formUnion(project.syncLockedTracks(with: id)) }
            } else if !ids.isEmpty {
                // No groups made: all tracks stay in sync together (§1.6).
                ids = Set(project.tracks.map(\.id))
            }
        }
        return project.tracks.indices.filter { ids.contains(project.tracks[$0].id) && kinds.contains(project.tracks[$0].kind) && !project.tracks[$0].isLocked }
    }

    // MARK: Copy

    /// Copies the selected range of the selected tracks.
    public static func copy(_ project: Project, _ selection: Selection, behavior: EditBehavior = EditBehavior(), storeDirectory: URL? = nil) throws -> Clipboard {
        let range = selection.range
        guard !range.isEmpty else { throw EditError.nothingSelected }
        var ids = selection.trackIDs
        if ids.isEmpty && behavior.selectAllIfNoneSelected { ids = Set(project.tracks.map(\.id)) }
        var items = [Clipboard.Item]()
        for t in project.tracks where ids.contains(t.id) {
            switch t.kind {
            case .audio:
                let clips = t.clips.compactMap { $0.trimmed(to: range) }.map { c -> Clip in
                    var cc = c.shifted(by: -range.start)
                    cc.id = UUID()
                    return cc
                }
                items.append(.init(kind: .audio, name: t.name, channelCount: t.channelCount, clips: clips, labels: []))
            case .label:
                let labels = t.labels.compactMap { l -> Label? in
                    let s = max(l.start, range.start), e = min(l.end, range.end)
                    if l.isPoint { return range.contains(l.start) ? Label(start: l.start - range.start, text: l.text) : nil }
                    guard e > s else { return nil }
                    return Label(start: s - range.start, end: e - range.start, text: l.text)
                }
                items.append(.init(kind: .label, name: t.name, channelCount: 0, clips: [], labels: labels))
            case .time:
                continue
            }
        }
        guard !items.isEmpty else { throw EditError.nothingSelected }
        return Clipboard(items: items, duration: range.duration, sourceStoreDirectory: storeDirectory)
    }

    // MARK: Delete family

    /// Removes the range from the given tracks, closing gaps per `ripple`.
    public static func deleteRange(_ project: inout Project, range: TimeRange, trackIndices: [Int], ripple: EditBehavior.Ripple) {
        guard !range.isEmpty else { return }
        let d = range.duration
        for ti in trackIndices where !project.tracks[ti].isLocked {
            switch project.tracks[ti].kind {
            case .audio:
                var out = [Clip]()
                for c in project.tracks[ti].clips {
                    if c.isLocked { out.append(c); continue }
                    guard c.range.overlaps(range) else {
                        out.append(ripple == .track && c.start >= range.end - timeEpsilon ? c.shifted(by: -d) : c)
                        continue
                    }
                    guard var r = c.removing(range) else { continue }
                    if ripple == .track && c.start > range.start + timeEpsilon {
                        r.start = range.start
                    }
                    out.append(r)
                }
                project.tracks[ti].clips = out
            case .label:
                project.tracks[ti].labels = project.tracks[ti].labels.compactMap { deleteRange(from: $0, range, shift: ripple == .track) }
            case .time:
                break
            }
        }
    }

    static func deleteRange(from l: Label, _ r: TimeRange, shift: Bool) -> Label? {
        let d = r.duration
        var x = l
        if l.isPoint {
            if l.start < r.start - timeEpsilon { return l }
            if l.start >= r.end - timeEpsilon {
                if shift { x.start -= d; x.end -= d }
                return x
            }
            return nil
        }
        if l.end <= r.start + timeEpsilon { return l }
        if l.start >= r.end - timeEpsilon {
            if shift { x.start -= d; x.end -= d }
            return x
        }
        if l.start >= r.start - timeEpsilon && l.end <= r.end + timeEpsilon { return nil }
        if shift {
            let ns = min(l.start, r.start)
            let ne = l.end > r.end ? l.end - d : r.start
            x.start = ns
            x.end = max(ns, ne)
        } else {
            if l.start < r.start && l.end > r.end { return l }
            if l.start < r.start { x.end = r.start } else { x.start = r.end }
        }
        return x
    }

    /// Cut (⌘X): copy then delete with gap closing.
    public static func cut(_ project: inout Project, _ selection: inout Selection, behavior: EditBehavior, storeDirectory: URL? = nil) throws -> Clipboard {
        let clip = try copy(project, selection, behavior: behavior, storeDirectory: storeDirectory)
        try delete(&project, &selection, behavior: behavior)
        return clip
    }

    /// Delete (⌫).
    public static func delete(_ project: inout Project, _ selection: inout Selection, behavior: EditBehavior) throws {
        guard !selection.isCursor else { throw EditError.nothingSelected }
        deleteRange(&project, range: selection.range, trackIndices: affectedTracks(project, selection, behavior), ripple: behavior.ripple)
        selection.setCursor(selection.start)
    }

    /// Delete and close gap in all tracks (⌃⌫).
    public static func rippleDeleteAllTracks(_ project: inout Project, _ selection: inout Selection) throws {
        guard !selection.isCursor else { throw EditError.nothingSelected }
        deleteRange(&project, range: selection.range, trackIndices: Array(project.tracks.indices), ripple: .track)
        selection.setCursor(selection.start)
    }

    /// Split Delete (⌥⌘K): remove the audio, leaving a gap.
    public static func splitDelete(_ project: inout Project, _ selection: inout Selection, behavior: EditBehavior) throws {
        guard !selection.isCursor else { throw EditError.nothingSelected }
        let r = selection.range
        for ti in affectedTracks(project, selection, behavior) {
            switch project.tracks[ti].kind {
            case .audio:
                var out = [Clip]()
                for c in project.tracks[ti].clips {
                    guard c.range.overlaps(r), !c.isLocked else { out.append(c); continue }
                    if let left = c.trimmed(to: TimeRange(c.start, r.start)) { out.append(left) }
                    if var right = c.trimmed(to: TimeRange(r.end, c.end)) {
                        if c.start < r.start - timeEpsilon { right.id = UUID() }
                        out.append(right)
                    }
                }
                project.tracks[ti].clips = out
            case .label:
                project.tracks[ti].labels = project.tracks[ti].labels.compactMap { deleteRange(from: $0, r, shift: false) }
            case .time:
                break
            }
        }
        selection.setCursor(r.start)
    }

    /// Split Cut (⌥⌘X).
    public static func splitCut(_ project: inout Project, _ selection: inout Selection, behavior: EditBehavior, storeDirectory: URL? = nil) throws -> Clipboard {
        let c = try copy(project, selection, behavior: behavior, storeDirectory: storeDirectory)
        try splitDelete(&project, &selection, behavior: behavior)
        return c
    }

    /// Silence Audio (⌘L).
    public static func silence(_ project: inout Project, _ selection: Selection, behavior: EditBehavior) throws {
        guard !selection.isCursor else { throw EditError.nothingSelected }
        let r = selection.range
        var touched = false
        for ti in affectedTracks(project, selection, behavior, kinds: [.audio]) {
            project.tracks[ti].clips = project.tracks[ti].clips.map { c in
                guard c.range.overlaps(r), !c.isLocked else { return c }
                touched = true
                return c.silencing(r)
            }
        }
        if !touched { throw EditError.noAudioInSelection }
    }

    /// Trim Audio (⌘T): keep only the selected part of clips that overlap the selection.
    public static func trimToSelection(_ project: inout Project, _ selection: Selection, behavior: EditBehavior) throws {
        guard !selection.isCursor else { throw EditError.nothingSelected }
        let r = selection.range
        for ti in affectedTracks(project, selection, behavior, kinds: [.audio]) {
            project.tracks[ti].clips = project.tracks[ti].clips.compactMap { c in
                guard !c.isLocked else { return c }
                return c.trimmed(to: r)
            }
        }
    }

    /// Trim tool: keeps only the part inside `range` of the clips the range overlaps on the given tracks.
    /// Clips the range does not touch, and locked clips or tracks, are left alone (T-05). Returns how many
    /// clips were trimmed.
    @discardableResult
    public static func trimClipsTouching(_ project: inout Project, range r: TimeRange, trackIDs: Set<TrackID>) -> Int {
        guard r.duration > timeEpsilon else { return 0 }
        var n = 0
        for ti in project.tracks.indices where trackIDs.contains(project.tracks[ti].id) && project.tracks[ti].kind == .audio && !project.tracks[ti].isLocked {
            project.tracks[ti].clips = project.tracks[ti].clips.compactMap { c in
                guard !c.isLocked, c.range.overlaps(r), !(c.start >= r.start - timeEpsilon && c.end <= r.end + timeEpsilon) else { return c }
                n += 1
                return c.trimmed(to: r)
            }
        }
        return n
    }

    /// Inserts `duration` seconds of time at `time` in the given tracks (splitting clips and
    /// pushing later material right). Used by Insert-and-preserve-sync and paste.
    public static func insertTime(_ project: inout Project, at time: Double, duration: Double, trackIndices: [Int]) {
        guard duration > 0 else { return }
        for ti in trackIndices where !project.tracks[ti].isLocked {
            switch project.tracks[ti].kind {
            case .audio:
                var out = [Clip]()
                for c in project.tracks[ti].clips {
                    if c.isLocked { out.append(c); continue }
                    if c.start >= time - timeEpsilon {
                        out.append(c.shifted(by: duration))
                    } else if let (l, r) = c.split(at: time) {
                        out.append(l)
                        out.append(r.shifted(by: duration))
                    } else {
                        out.append(c)
                    }
                }
                project.tracks[ti].clips = out
            case .label:
                project.tracks[ti].labels = project.tracks[ti].labels.map { l in
                    var x = l
                    if l.start >= time - timeEpsilon {
                        x.start += duration
                        x.end += duration
                    } else if l.end > time {
                        x.end += duration
                    }
                    return x
                }
            case .time:
                break
            }
        }
    }

    /// Duplicate (⌘D): copies the selection into new tracks at the same time position.
    public static func duplicate(_ project: inout Project, _ selection: inout Selection, behavior: EditBehavior) throws {
        let clip = try copy(project, selection, behavior: behavior)
        var newIDs = Set<TrackID>()
        var insertAt = (affectedTracks(project, selection, behavior).max() ?? (project.tracks.count - 1)) + 1
        for item in clip.items {
            var t = item.kind == .label ? Track.labels(name: item.name) : Track.audio(name: item.name, channels: item.channelCount, color: .automatic(index: project.tracks.count))
            t.clips = item.clips.map { $0.shifted(by: selection.start) }
            t.labels = item.labels.map { var l = $0; l.start += selection.start; l.end += selection.start; return l }
            project.tracks.insert(t, at: min(insertAt, project.tracks.count))
            insertAt += 1
            newIDs.insert(t.id)
        }
        selection.trackIDs = newIDs
    }
}
