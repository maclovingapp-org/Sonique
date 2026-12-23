import Foundation

/// Edits on an object selection (clips or labels). They never touch audio outside the selected objects,
/// whatever the time selection is (UX rebuild §1.5; findings T-01, T-02). Locked clips and clips or labels
/// on locked tracks are never changed.
extension Edit {
    /// The clips in `ids` (groups expanded) that may be changed.
    public static func editableClipIDs(_ project: Project, _ ids: Set<ClipID>) -> Set<ClipID> {
        let all = expandGroups(project, ids: ids)
        var out = Set<ClipID>()
        for t in project.tracks where !t.isLocked {
            for c in t.clips where all.contains(c.id) && !c.isLocked { out.insert(c.id) }
        }
        return out
    }

    /// The labels in `ids` that may be changed.
    public static func editableLabelIDs(_ project: Project, _ ids: Set<LabelID>) -> Set<LabelID> {
        var out = Set<LabelID>()
        for t in project.tracks where t.kind == .label && !t.isLocked {
            for l in t.labels where ids.contains(l.id) { out.insert(l.id) }
        }
        return out
    }

    /// Removes the clips (and nothing else). Returns how many were removed.
    @discardableResult
    public static func deleteClips(_ project: inout Project, ids: Set<ClipID>) -> Int {
        let ok = editableClipIDs(project, ids)
        var n = 0
        for ti in project.tracks.indices {
            let before = project.tracks[ti].clips.count
            project.tracks[ti].clips.removeAll { ok.contains($0.id) }
            n += before - project.tracks[ti].clips.count
        }
        return n
    }

    /// Copies whole clips, keeping their spacing and their tracks' order. Times are relative to the
    /// earliest clip.
    public static func copyClips(_ project: Project, ids: Set<ClipID>, storeDirectory: URL? = nil) throws -> Clipboard {
        let all = expandGroups(project, ids: ids)
        let chosen = project.tracks.flatMap { t in t.clips.filter { all.contains($0.id) } }
        guard let start = chosen.map(\.start).min(), let end = chosen.map(\.end).max() else { throw EditError.nothingSelected }
        var items: [Clipboard.Item] = []
        for t in project.tracks where t.kind == .audio {
            let clips = t.clips.filter { all.contains($0.id) }.map { c -> Clip in
                var cc = c.shifted(by: -start)
                cc.id = UUID()
                cc.groupID = nil
                return cc
            }
            guard !clips.isEmpty else { continue }
            items.append(.init(kind: .audio, name: t.name, channelCount: t.channelCount, clips: clips, labels: []))
        }
        return Clipboard(items: items, duration: end - start, sourceStoreDirectory: storeDirectory)
    }

    /// Copies labels with times relative to the earliest one.
    public static func copyLabels(_ project: Project, ids: Set<LabelID>) throws -> Clipboard {
        let chosen = project.tracks.flatMap { t in t.labels.filter { ids.contains($0.id) } }
        guard let start = chosen.map(\.start).min(), let end = chosen.map(\.end).max() else { throw EditError.nothingSelected }
        var items: [Clipboard.Item] = []
        for t in project.tracks where t.kind == .label {
            let labels = t.labels.filter { ids.contains($0.id) }.map { Label(start: $0.start - start, end: $0.end - start, text: $0.text) }
            guard !labels.isEmpty else { continue }
            items.append(.init(kind: .label, name: t.name, channelCount: 0, clips: [], labels: labels))
        }
        return Clipboard(items: items, duration: max(end - start, 0), sourceStoreDirectory: nil)
    }

    /// Puts a copy of each clip right after the original on the same track (T-39). With `pushLater`, later
    /// clips on that track move right to make room. Returns the copies' IDs.
    @discardableResult
    public static func duplicateClips(_ project: inout Project, ids: Set<ClipID>, pushLater: Bool) -> Set<ClipID> {
        let ok = editableClipIDs(project, ids)
        var copies = Set<ClipID>()
        for ti in project.tracks.indices where project.tracks[ti].clips.contains(where: { ok.contains($0.id) }) {
            let originals = project.tracks[ti].clips.filter { ok.contains($0.id) }.sorted { $0.start < $1.start }
            guard let first = originals.first?.start, let last = originals.map(\.end).max() else { continue }
            let span = last - first
            if pushLater {
                for k in project.tracks[ti].clips.indices where !ok.contains(project.tracks[ti].clips[k].id)
                    && project.tracks[ti].clips[k].start >= last - timeEpsilon && !project.tracks[ti].clips[k].isLocked {
                    project.tracks[ti].clips[k].start += span
                }
            }
            for c in originals {
                var copy = c
                copy.id = UUID()
                copy.groupID = nil
                copy.start = c.start + span
                project.tracks[ti].clips.append(copy)
                copies.insert(copy.id)
            }
        }
        return copies
    }
}
