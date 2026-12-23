import Foundation

extension Edit {
    /// Adds a track after the last selected track and selects it.
    @discardableResult
    public static func addTrack(_ project: inout Project, _ selection: inout Selection, kind: TrackKind, channels: Int = 1, name: String? = nil) -> TrackID {
        var t: Track
        switch kind {
        case .audio:
            let n = project.audioTracks.count + 1
            t = .audio(name: name ?? (channels == 2 ? "Stereo \(n)" : "Audio \(n)"), channels: channels, color: .automatic(index: project.tracks.count))
        case .label: t = .labels(name: name ?? "Labels")
        case .time:
            if let existing = project.timeTrack { return existing.id }
            t = .time()
        }
        let after = project.tracks.indices.last { selection.trackIDs.contains(project.tracks[$0].id) } ?? (project.tracks.count - 1)
        project.tracks.insert(t, at: min(after + 1, project.tracks.count))
        selection.trackIDs = [t.id]
        return t.id
    }

    public static func removeTracks(_ project: inout Project, ids: Set<TrackID>) {
        project.tracks.removeAll { ids.contains($0.id) && !$0.isLocked && !$0.clips.contains(where: \.isLocked) }
    }

    public static func duplicateTracks(_ project: inout Project, ids: Set<TrackID>) {
        var offset = 0
        for (i, t) in project.tracks.enumerated() where ids.contains(t.id) {
            var copy = t
            copy.id = UUID()
            copy.name = t.name + " copy"
            copy.clips = t.clips.map { var c = $0; c.id = UUID(); return c }
            copy.labels = t.labels.map { var l = $0; l.id = UUID(); return l }
            copy.effects = t.effects.map { var e = $0; e.id = UUID(); return e }
            project.tracks.insert(copy, at: i + 1 + offset)
            offset += 1
        }
    }

    public enum TrackMove: String, Sendable { case up, down, top, bottom }

    public static func moveTracks(_ project: inout Project, ids: Set<TrackID>, _ move: TrackMove) {
        let moving = project.tracks.filter { ids.contains($0.id) }
        guard !moving.isEmpty else { return }
        switch move {
        case .top:
            project.tracks = moving + project.tracks.filter { !ids.contains($0.id) }
        case .bottom:
            project.tracks = project.tracks.filter { !ids.contains($0.id) } + moving
        case .up:
            for i in project.tracks.indices.dropFirst() where ids.contains(project.tracks[i].id) && !ids.contains(project.tracks[i - 1].id) {
                project.tracks.swapAt(i, i - 1)
            }
        case .down:
            for i in project.tracks.indices.dropLast().reversed() where ids.contains(project.tracks[i].id) && !ids.contains(project.tracks[i + 1].id) {
                project.tracks.swapAt(i, i + 1)
            }
        }
    }

    /// Moves a track to `index` (drag reordering in the header column).
    public static func moveTrack(_ project: inout Project, id: TrackID, to index: Int) {
        guard let from = project.trackIndex(id: id) else { return }
        let t = project.tracks.remove(at: from)
        project.tracks.insert(t, at: index.clamped(0, project.tracks.count))
    }

    /// Split Stereo to Mono (centred) or Split Stereo Track (panned hard L/R).
    public static func splitStereo(_ project: inout Project, id: TrackID, panned: Bool) throws {
        guard let i = project.trackIndex(id: id), project.tracks[i].channelCount >= 2 else { throw EditError.invalidOperation("Select a stereo track.") }
        let src = project.tracks[i]
        guard !src.isLocked, !src.clips.contains(where: \.isLocked) else { throw EditError.invalidOperation("Unlock the track and its clips before splitting channels.") }
        var out = [Track]()
        for ch in 0..<src.channelCount {
            var t = src
            t.id = UUID()
            t.channelCount = 1
            t.inputChannels = [src.inputChannels.indices.contains(ch) ? src.inputChannels[ch] : ch]
            t.name = src.name + (src.channelCount == 2 ? (ch == 0 ? " - L" : " - R") : " - \(ch + 1)")
            t.pan = panned && src.channelCount == 2 ? (ch == 0 ? -1 : 1) : 0
            t.clips = src.clips.map { c in
                var nc = c
                nc.id = UUID()
                nc.channels = [c.channels[min(ch, c.channels.count - 1)]]
                nc.renderCache = c.renderCache.map { rc in
                    var r = rc
                    r.channels = [rc.channels[min(ch, rc.channels.count - 1)]]
                    return r
                }
                return nc
            }
            out.append(t)
        }
        project.tracks.replaceSubrange(i...i, with: out)
    }

    /// Make Stereo Track from two mono tracks (left = first). Builds new stereo clips over the
    /// union of both tracks' clips, padding with silence — no audio is re-rendered.
    public static func makeStereo(_ project: inout Project, leftID: TrackID, rightID: TrackID) throws {
        guard let li = project.trackIndex(id: leftID), let ri = project.trackIndex(id: rightID),
              project.tracks[li].kind == .audio, project.tracks[ri].kind == .audio,
              project.tracks[li].channelCount == 1, project.tracks[ri].channelCount == 1
        else { throw EditError.invalidOperation("Select two mono audio tracks.") }
        guard !project.tracks[li].isLocked, !project.tracks[ri].isLocked,
              !(project.tracks[li].clips + project.tracks[ri].clips).contains(where: \.isLocked)
        else { throw EditError.invalidOperation("Unlock both tracks and their clips before combining channels.") }
        let rate = project.sampleRate
        let lc = try project.tracks[li].clips.map { try $0.flattenedForJoin(projectRate: rate) }
        let rc = try project.tracks[ri].clips.map { try $0.flattenedForJoin(projectRate: rate) }
        for c in lc + rc where c.sampleRate != rate || c.stretch != 1 || c.speed != 1 {
            _ = c
            throw EditError.incompatibleClips("Both tracks must use the project sample rate.")
        }
        // Union of time ranges.
        var ranges = (lc + rc).map(\.range).sorted { $0.start < $1.start }
        var merged = [TimeRange]()
        for r in ranges {
            if let last = merged.last, r.start <= last.end + timeEpsilon {
                merged[merged.count - 1] = TimeRange(last.start, max(last.end, r.end))
            } else { merged.append(r) }
        }
        ranges = merged
        func channel(_ clips: [Clip], _ r: TimeRange) -> SampleSequence {
            var seq = SampleSequence()
            var cursor = r.start
            let total = Int64((r.duration * rate).rounded())
            for c in clips.sorted(by: { $0.start < $1.start }) where c.range.overlaps(r) {
                guard let t = c.trimmed(to: r) else { continue }
                let gap = Int64(((t.start - cursor) * rate).rounded())
                if gap > 0 { seq.append(contentsOf: .silence(length: gap)) }
                seq.append(contentsOf: t.channels[0].slice(from: t.trimStart, count: t.visibleSourceLength))
                cursor = t.end
            }
            if seq.length < total { seq.append(contentsOf: .silence(length: total - seq.length)) }
            return seq.slice(from: 0, count: total)
        }
        var t = project.tracks[li]
        t.channelCount = 2
        t.inputChannels = [project.tracks[li].inputChannels.first ?? 0, project.tracks[ri].inputChannels.first ?? 1]
        t.clips = ranges.map { r in
            Clip(name: t.name, start: r.start, sampleRate: rate, channels: [channel(lc, r), channel(rc, r)])
        }
        project.tracks[li] = t
        project.tracks.remove(at: ri)
    }

    public static func swapChannels(_ project: inout Project, id: TrackID) {
        guard let i = project.trackIndex(id: id), project.tracks[i].channelCount == 2,
              !project.tracks[i].isLocked, !project.tracks[i].clips.contains(where: \.isLocked) else { return }
        project.tracks[i].clips = project.tracks[i].clips.map { c in
            var nc = c
            nc.channels.reverse()
            if var rc = c.renderCache {
                rc.channels.reverse()
                nc.renderCache = rc
            }
            return nc
        }
    }

    public enum Alignment: String, CaseIterable, Sendable {
        case endToEnd = "Align End to End"
        case together = "Align Together"
        case startToZero = "Start to Zero"
        case startToCursor = "Start to Cursor/Selection Start"
        case startToSelectionEnd = "Start to Selection End"
        case endToCursor = "End to Cursor/Selection Start"
        case endToSelectionEnd = "End to Selection End"
    }

    /// Tracks ▸ Align. When `moveSelection`, the selection follows the moved audio.
    public static func align(_ project: inout Project, _ selection: inout Selection, _ mode: Alignment, moveSelection: Bool) {
        let indices = project.tracks.indices.filter { selection.trackIDs.contains(project.tracks[$0].id) && project.tracks[$0].kind != .time && !project.tracks[$0].isLocked && !project.tracks[$0].clips.contains(where: \.isLocked) }
        guard !indices.isEmpty else { return }
        func shift(_ ti: Int, _ d: Double) {
            project.tracks[ti].clips = project.tracks[ti].clips.map { $0.shifted(by: d) }
            project.tracks[ti].labels = project.tracks[ti].labels.map { var l = $0; l.start += d; l.end += d; return l }
        }
        let starts = indices.map { project.tracks[$0].startTime }
        let firstStart = starts.min() ?? 0
        var moved = 0.0
        switch mode {
        case .endToEnd:
            var cursor = project.tracks[indices[0]].endTime
            for ti in indices.dropFirst() {
                let d = cursor - project.tracks[ti].startTime
                shift(ti, d)
                cursor = project.tracks[ti].endTime
            }
        case .together:
            for ti in indices { shift(ti, firstStart - project.tracks[ti].startTime) }
        default:
            let target: Double
            let useEnd: Bool
            switch mode {
            case .startToZero: target = 0; useEnd = false
            case .startToCursor: target = selection.start; useEnd = false
            case .startToSelectionEnd: target = selection.end; useEnd = false
            case .endToCursor: target = selection.start; useEnd = true
            default: target = selection.end; useEnd = true
            }
            let anchor = useEnd ? (indices.map { project.tracks[$0].endTime }.max() ?? 0) : firstStart
            moved = target - anchor
            for ti in indices { shift(ti, moved) }
        }
        if moveSelection && moved != 0 {
            selection.setRange(selection.start + moved, selection.end + moved)
        }
    }

    public enum TrackSort: String, Sendable { case startTime, name }

    public static func sortTracks(_ project: inout Project, by key: TrackSort) {
        switch key {
        case .startTime:
            project.tracks.sort { a, b in
                if a.kind == .time { return false }
                if b.kind == .time { return true }
                return a.startTime < b.startTime
            }
        case .name:
            project.tracks.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// Puts the given tracks in one sync-lock group (or removes them when `nil`).
    public static func setSyncLockGroup(_ project: inout Project, ids: Set<TrackID>, grouped: Bool) {
        let g = grouped ? UUID() : nil
        for i in project.tracks.indices where ids.contains(project.tracks[i].id) { project.tracks[i].syncLockGroup = g }
    }
}
