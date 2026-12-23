import Foundation

extension Clip {
    /// Source sample index (rounded) for a timeline time, clamped to the source bounds.
    public func sourceIndex(at t: Double) -> Int64 {
        Int64(sourcePosition(at: t).rounded()).clamped(0, sourceLength)
    }

    /// Visible range on the timeline.
    public var range: TimeRange { TimeRange(start, end) }

    /// A copy limited to the part of the clip visible inside `r` (non-destructive: trims only).
    public func trimmed(to r: TimeRange) -> Clip? {
        let a = max(r.start, start), b = min(r.end, end)
        guard b - a > timeEpsilon else { return nil }
        var c = self
        let sa = sourceIndex(at: a), sb = sourceIndex(at: b)
        guard sb > sa else { return nil }
        c.trimStart = sa
        c.trimEnd = sourceLength - sb
        c.start = timelineTime(ofSample: Double(sa))
        if a - start > timeEpsilon { c.fadeIn = .none }
        if end - b > timeEpsilon { c.fadeOut = .none }
        c.clampFades()
        return c
    }

    /// Splits at timeline time `t` (strictly inside the clip). Both halves share the sources.
    public func split(at t: Double) -> (left: Clip, right: Clip)? {
        guard t - start > timeEpsilon, end - t > timeEpsilon else { return nil }
        let s = sourceIndex(at: t)
        guard s > trimStart, s < sourceLength - trimEnd else { return nil }
        var left = self
        left.trimEnd = sourceLength - s
        left.fadeOut = .none
        var right = self
        right.id = UUID()
        right.trimStart = s
        right.start = timelineTime(ofSample: Double(s))
        right.fadeIn = .none
        left.clampFades()
        right.clampFades()
        return (left, right)
    }

    /// Removes the visible audio in `r` and closes the gap inside the clip.
    /// Returns nil when nothing remains. The clip's start is unchanged.
    public func removing(_ r: TimeRange) -> Clip? {
        let a = max(r.start, start), b = min(r.end, end)
        guard b - a > timeEpsilon else { return self }
        if a - start <= timeEpsilon && end - b <= timeEpsilon { return nil }
        let sa = sourceIndex(at: a), sb = sourceIndex(at: b)
        var c = self
        c.channels = channels.map { $0.slice(from: 0, count: sa) + $0.slice(from: sb, count: sourceLength - sb) }
        c.renderCache = nil
        let la = localTime(at: a), lb = localTime(at: b), removed = lb - la
        c.envelope.points = envelope.points.compactMap { p in
            if p.time <= la + timeEpsilon { return p }
            if p.time < lb - timeEpsilon { return nil }
            return EnvelopePoint(time: p.time - removed, value: p.value, curve: p.curve)
        }
        c.spectralMask = spectralMask.compactMap { m in
            if m.endTime <= la { return m }
            if m.startTime >= lb { var mm = m; mm.startTime -= removed; mm.endTime -= removed; return mm }
            return nil
        }
        c.clampFades()
        return c
    }

    /// Replaces the visible audio in `r` with digital silence (length unchanged).
    public func silencing(_ r: TimeRange) -> Clip {
        let a = max(r.start, start), b = min(r.end, end)
        guard b - a > timeEpsilon else { return self }
        let sa = sourceIndex(at: a), sb = sourceIndex(at: b)
        var c = self
        c.channels = channels.map { $0.replacing(from: sa, count: sb - sa, with: .silence(length: sb - sa)) }
        c.renderCache = nil
        return c
    }

    /// Replaces the visible audio in `r` with `replacement` sequences of the same rate.
    /// `replacement` covers exactly the selected source span and may differ in length.
    public func replacing(_ r: TimeRange, with replacement: [SampleSequence]) -> Clip {
        let a = max(r.start, start), b = min(r.end, end)
        let sa = sourceIndex(at: a), sb = sourceIndex(at: max(b, a))
        var c = self
        c.channels = channels.enumerated().map { i, seq in
            seq.replacing(from: sa, count: sb - sa, with: replacement[min(i, replacement.count - 1)])
        }
        let delta = Double((replacement.first?.length ?? 0) - (sb - sa)) * timelineSecondsPerSample
        if delta != 0 {
            let lb = localTime(at: b)
            c.envelope.points = envelope.points.map { p in
                p.time >= lb - timeEpsilon ? EnvelopePoint(time: p.time + delta, value: p.value, curve: p.curve) : p
            }
        }
        c.renderCache = nil
        c.clampFades()
        return c
    }

    /// Keeps fade lengths within the clip duration.
    public mutating func clampFades() {
        let d = duration
        fadeIn.length = fadeIn.length.clamped(0, d)
        fadeOut.length = fadeOut.length.clamped(0, max(d - fadeIn.length, 0))
    }

    /// Moves the clip on the timeline.
    public func shifted(by delta: Double) -> Clip {
        var c = self
        c.start += delta
        return c
    }

    /// Same audio parameters, so clips can be joined without re-rendering.
    public func isJoinable(with o: Clip) -> Bool {
        sampleRate == o.sampleRate && stretch == o.stretch && speed == o.speed && pitchCents == o.pitchCents
            && channelCount == o.channelCount && spectralMask.isEmpty && o.spectralMask.isEmpty
    }

    /// Converts the clip to `channels` channels without new audio when possible:
    /// mono→N duplicates the sequence; N→fewer keeps the first channels.
    public func withChannelCount(_ n: Int) -> Clip {
        guard n != channelCount, n > 0, let first = channels.first else { return self }
        var c = self
        if n > channelCount {
            c.channels = (0..<n).map { i in i < channels.count ? channels[i] : (channelCount == 1 ? first : .silence(length: sourceLength)) }
        } else {
            c.channels = Array(channels.prefix(n))
        }
        c.renderCache = nil
        return c
    }
}
