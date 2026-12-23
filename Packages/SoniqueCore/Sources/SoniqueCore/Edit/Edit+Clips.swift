import Foundation

extension Edit {
    // MARK: Split family

    /// Split (⌘I): splits clips in the affected tracks at the selection edges (or the cursor).
    public static func split(_ project: inout Project, _ selection: Selection, behavior: EditBehavior) {
        let times = selection.isCursor ? [selection.start] : [selection.start, selection.end]
        for ti in affectedTracks(project, selection, behavior, kinds: [.audio]) {
            for t in times { splitTrack(&project.tracks[ti], at: t) }
        }
    }

    /// Splits every unlocked clip of `track` that spans `t`.
    public static func splitTrack(_ track: inout Track, at t: Double) {
        guard !track.isLocked else { return }
        var out = [Clip]()
        for c in track.clips {
            if !c.isLocked, let (l, r) = c.split(at: t) {
                out.append(l)
                out.append(r)
            } else {
                out.append(c)
            }
        }
        track.clips = out
    }

    /// Split New (⌥⌘I): moves the selected audio into new tracks, leaving a gap.
    public static func splitNew(_ project: inout Project, _ selection: inout Selection, behavior: EditBehavior) throws {
        guard !selection.isCursor else { throw EditError.nothingSelected }
        let r = selection.range
        var inserts = [(Int, Track)]()
        for ti in affectedTracks(project, selection, behavior, kinds: [.audio]) {
            let src = project.tracks[ti]
            var t = Track.audio(name: src.name, channels: src.channelCount, color: src.color)
            t.clips = src.clips.compactMap { c in
                guard !c.isLocked else { return nil }
                guard var x = c.trimmed(to: r) else { return nil }
                x.id = UUID()
                return x
            }
            guard !t.clips.isEmpty else { continue }
            inserts.append((ti, t))
        }
        try splitDelete(&project, &selection, behavior: behavior)
        var ids = Set<TrackID>()
        for (offset, (ti, t)) in inserts.enumerated() {
            project.tracks.insert(t, at: min(ti + 1 + offset, project.tracks.count))
            ids.insert(t.id)
        }
        selection.setRange(r.start, r.end)
        selection.trackIDs = ids
    }

    /// Join (⌘J): merges the clips inside the selection on each track into one clip,
    /// filling gaps with silence. Clips must share rate/stretch/speed/pitch, or have a valid
    /// render cache (in which case the rendered audio is joined).
    public static func join(_ project: inout Project, _ selection: Selection, behavior: EditBehavior) throws {
        let r = selection.range
        for ti in affectedTracks(project, selection, behavior, kinds: [.audio]) {
            let rate = project.sampleRate
            let inside = project.tracks[ti].clips.filter { $0.range.overlaps(r) || (r.isEmpty && $0.contains(r.start)) }.sorted { $0.start < $1.start }
            guard inside.count > 1, !inside.contains(where: \.isLocked) else { continue }
            let normalized = try inside.map { try $0.flattenedForJoin(projectRate: rate) }
            guard let first = normalized.first else { continue }
            for c in normalized.dropFirst() where !first.isJoinable(with: c) {
                throw EditError.incompatibleClips("Clips with different sample rates, speeds or pitch can't be joined.")
            }
            var seqs = Array(repeating: SampleSequence(), count: first.channelCount)
            var env = Envelope(points: [], defaultValue: first.envelope.defaultValue, interpolation: first.envelope.interpolation)
            var cursor = first.start
            let spsTimeline = first.timelineSecondsPerSample
            let needsPoints = normalized.contains { !$0.envelope.points.isEmpty || $0.gainDB != 0 }
            for c in normalized {
                let gap = c.start - cursor
                if gap > timeEpsilon {
                    let n = Int64((gap / spsTimeline).rounded())
                    for i in seqs.indices { seqs[i].append(contentsOf: .silence(length: n)) }
                }
                let base = seqs[0].length
                for i in seqs.indices {
                    seqs[i].append(contentsOf: c.channels[i].slice(from: c.trimStart, count: c.visibleSourceLength))
                }
                // Carry envelope and static gain, re-based to the joined clip. Boundary points
                // pin each clip's gain so neighbours' automation never bleeds across.
                if needsPoints {
                    let g = Decibels_toLinear(c.gainDB)
                    let l0 = c.localTime(at: c.start), l1 = c.localTime(at: c.end)
                    let t0 = Double(base) * spsTimeline
                    let t1 = Double(base + c.visibleSourceLength) * spsTimeline
                    env.insert(EnvelopePoint(time: t0, value: g * c.envelope.value(at: l0)))
                    for p in c.envelope.points where p.time > l0 + timeEpsilon && p.time < l1 - timeEpsilon {
                        env.insert(EnvelopePoint(time: t0 + (p.time - l0), value: g * p.value, curve: p.curve))
                    }
                    env.insert(EnvelopePoint(time: max(t0, t1 - spsTimeline), value: g * c.envelope.value(at: l1)))
                }
                cursor = c.end
            }
            var joined = first
            joined.id = UUID()
            joined.channels = seqs
            joined.trimStart = 0
            joined.trimEnd = 0
            joined.gainDB = 0
            joined.envelope = env
            joined.fadeIn = first.fadeIn
            joined.fadeOut = normalized.last?.fadeOut ?? .none
            joined.renderCache = nil
            let ids = Set(inside.map(\.id))
            project.tracks[ti].clips.removeAll { ids.contains($0.id) }
            project.tracks[ti].clips.append(joined)
        }
    }

    // MARK: Clip moves and shaping

    /// Moves clips by `delta` seconds and optionally to another track (by index offset).
    public static func moveClips(_ project: inout Project, ids: Set<ClipID>, by delta: Double, trackOffset: Int = 0) {
        guard delta != 0 || trackOffset != 0 else { return }
        var moving = [(Int, Clip)]()
        let audioIndices = project.tracks.indices.filter { project.tracks[$0].kind == .audio }
        for ti in project.tracks.indices where project.tracks[ti].kind == .audio && !project.tracks[ti].isLocked {
            var dest = ti
            if trackOffset != 0, let pos = audioIndices.firstIndex(of: ti) {
                dest = audioIndices[(pos + trackOffset).clamped(0, audioIndices.count - 1)]
            }
            guard !project.tracks[dest].isLocked else { continue }
            let eligible = project.tracks[ti].clips.filter { ids.contains($0.id) && !$0.isLocked }
            // Tracks accept mono and stereo clips. Widen the bus without discarding source channels.
            project.tracks[dest].channelCount = max(project.tracks[dest].channelCount, eligible.map(\.channelCount).max() ?? 1)
            let movingIDs = Set(eligible.map(\.id))
            for c in eligible { moving.append((dest, c)) }
            project.tracks[ti].clips.removeAll { movingIDs.contains($0.id) }
        }
        for (dest, c) in moving {
            var nc = c.shifted(by: delta)
            nc.start = max(0, nc.start)
            project.tracks[dest].clips.append(nc)
        }
    }

    /// Drags a clip's left edge to `time` (trim or extend back into hidden audio).
    public static func trimClipStart(_ clip: inout Clip, to time: Double) {
        let sourceStart = clip.sourceStart
        let t = time.clamped(sourceStart, clip.end - clip.timelineSecondsPerSample)
        let s = clip.sourceIndex(at: t)
        clip.trimStart = s.clamped(0, clip.sourceLength - clip.trimEnd - 1)
        clip.start = sourceStart + Double(clip.trimStart) * clip.timelineSecondsPerSample
        clip.clampFades()
    }

    /// Drags a clip's right edge to `time` (trim or extend into hidden audio).
    public static func trimClipEnd(_ clip: inout Clip, to time: Double) {
        let t = time.clamped(clip.start + clip.timelineSecondsPerSample, clip.sourceEnd)
        let s = clip.sourceIndex(at: t)
        clip.trimEnd = (clip.sourceLength - s).clamped(0, clip.sourceLength - clip.trimStart - 1)
        clip.clampFades()
    }

    /// Time-stretches a clip so its visible duration becomes `duration`, anchored at the left
    /// (`anchorLeft`) or right edge. Envelope times scale with it.
    public static func stretchClip(_ clip: inout Clip, toDuration duration: Double, anchorLeft: Bool) {
        guard duration > 0.001, clip.duration > 0 else { return }
        let factor = duration / clip.duration
        let newStretch = (clip.stretch * factor).clamped(0.05, 20)
        let applied = newStretch / clip.stretch
        let oldEnd = clip.end
        let oldSourceStart = clip.sourceStart
        clip.envelope = clip.envelope.scaled(by: applied)
        clip.spectralMask = clip.spectralMask.map { m in
            var x = m
            x.startTime *= applied
            x.endTime *= applied
            return x
        }
        clip.stretch = newStretch
        if anchorLeft {
            // Keep the visible start where it is.
            _ = oldSourceStart
        } else {
            clip.start = oldEnd - clip.duration
        }
        clip.fadeIn.length *= applied
        clip.fadeOut.length *= applied
        clip.clampFades()
        clip.renderCache = nil
    }

    /// Changes clip speed (resample: pitch and duration change together), anchored left.
    public static func setClipSpeed(_ clip: inout Clip, _ speed: Double) {
        let s = speed.clamped(0.01, 50)
        let factor = clip.speed / s
        clip.envelope = clip.envelope.scaled(by: factor)
        clip.fadeIn.length *= factor
        clip.fadeOut.length *= factor
        clip.speed = s
        clip.clampFades()
        clip.renderCache = nil
    }

    /// Sets a non-destructive pitch shift in cents.
    public static func setClipPitch(_ clip: inout Clip, cents: Double) {
        clip.pitchCents = cents.clamped(-2400, 2400)
        clip.renderCache = nil
    }

    /// Mutates a clip found anywhere in the project.
    @discardableResult
    public static func updateClip(_ project: inout Project, id: ClipID, _ body: (inout Clip) -> Void) -> Bool {
        guard let (ti, ci) = project.locate(clip: id), !project.tracks[ti].isLocked else { return false }
        let original = project.tracks[ti].clips[ci]
        var edited = original
        body(&edited)
        if original.isLocked {
            guard !edited.isLocked else { return false }
            // Unlocking never carries an incidental audio edit with it.
            project.tracks[ti].clips[ci].isLocked = false
        } else {
            project.tracks[ti].clips[ci] = edited
        }
        return true
    }

    /// Brings clips to the top of the draw/playback order.
    public static func bringToFront(_ project: inout Project, ids: Set<ClipID>) {
        for ti in project.tracks.indices where !project.tracks[ti].isLocked {
            let front = project.tracks[ti].clips.filter { ids.contains($0.id) && !$0.isLocked }
            project.tracks[ti].clips.removeAll { ids.contains($0.id) && !$0.isLocked }
            project.tracks[ti].clips.append(contentsOf: front)
        }
    }

    /// Groups clips so they select and move together.
    public static func group(_ project: inout Project, ids: Set<ClipID>) {
        let g = UUID()
        for id in ids { updateClip(&project, id: id) { $0.groupID = g } }
    }

    public static func ungroup(_ project: inout Project, ids: Set<ClipID>) {
        for id in ids { updateClip(&project, id: id) { $0.groupID = nil } }
    }

    /// All clips sharing a group with any of `ids`.
    public static func expandGroups(_ project: Project, ids: Set<ClipID>) -> Set<ClipID> {
        var groups = Set<UUID>()
        for t in project.tracks { for c in t.clips where ids.contains(c.id) { if let g = c.groupID { groups.insert(g) } } }
        guard !groups.isEmpty else { return ids }
        var out = ids
        for t in project.tracks { for c in t.clips where c.groupID.map(groups.contains) == true { out.insert(c.id) } }
        return out
    }
}

@inline(__always) func Decibels_toLinear(_ db: Double) -> Double { db <= -144 ? 0 : pow(10, db / 20) }

extension Clip {
    /// A plain project-rate clip with identical sound: clips needing a render use their valid
    /// render cache. Throws `renderPending` when the cache isn't ready yet.
    public func flattened(projectRate: Double) throws -> Clip { try flattenedForJoin(projectRate: projectRate) }

    /// For joining: clips needing a render use their valid cache as plain project-rate audio.
    func flattenedForJoin(projectRate: Double) throws -> Clip {
        guard needsRender(projectRate: projectRate) else { return self }
        guard let cache = renderCache, hasValidCache(projectRate: projectRate) else { throw EditError.renderPending }
        var c = self
        let ratio = projectRate / sampleRate * stretch / speed
        c.channels = cache.channels
        c.sampleRate = projectRate
        c.trimStart = Int64((Double(trimStart) * ratio).rounded())
        c.trimEnd = max(0, (cache.channels.first?.length ?? 0) - c.trimStart - Int64((duration * projectRate).rounded()))
        c.stretch = 1
        c.speed = 1
        c.pitchCents = 0
        c.spectralMask = []
        c.renderCache = nil
        return c
    }
}
