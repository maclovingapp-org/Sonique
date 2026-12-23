import Foundation

/// Finds silent stretches in clips using the block summaries (fast, no full decode).
public enum SilenceDetection {
    /// Timeline ranges within `clip` ∩ `limit` whose peak level stays below `thresholdDB`
    /// for at least `minDuration` seconds.
    public static func silentRanges(in clip: Clip, store: BlockStore, thresholdDB: Double, minDuration: Double, limit: TimeRange? = nil) -> [TimeRange] {
        let threshold = Float(pow(10, thresholdDB / 20))
        let stride = BlockSummary.fineStride
        let visible = TimeRange(max(clip.start, limit?.start ?? clip.start), min(clip.end, limit?.end ?? clip.end))
        guard visible.duration > 0 else { return [] }
        let s0 = clip.sourceIndex(at: visible.start), s1 = clip.sourceIndex(at: visible.end)
        let points = Int((s1 - s0) / Int64(stride)) + 1
        var loud = [Bool](repeating: false, count: points)
        for ch in clip.channels {
            let reader = SequenceReader(store: store, sequence: ch)
            var entries = [SummaryEntry](repeating: .zero, count: points)
            entries.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                reader.summary(from: s0, count: s1 - s0, samplesPerPoint: Double(stride), points: points, into: base)
            }
            for i in 0..<points where max(abs(entries[i].min), abs(entries[i].max)) >= threshold { loud[i] = true }
        }
        var out = [TimeRange]()
        var runStart: Int?
        func close(_ end: Int) {
            guard let rs = runStart else { return }
            let a = clip.timelineTime(ofSample: Double(s0 + Int64(rs * stride)))
            let b = min(clip.timelineTime(ofSample: Double(s0 + Int64(end * stride))), visible.end)
            if b - a >= minDuration { out.append(TimeRange(a, b)) }
            runStart = nil
        }
        for i in 0..<points {
            if !loud[i] { if runStart == nil { runStart = i } } else { close(i) }
        }
        close(points)
        return out
    }
}

extension Edit {
    /// Split at Silences (splits in the middle of each silence) or Detach at Silences
    /// (removes the silences, leaving separate clips).
    public static func splitAtSilences(_ project: inout Project, _ selection: Selection, store: BlockStore, thresholdDB: Double, minDuration: Double, detach: Bool, behavior: EditBehavior) {
        for ti in affectedTracks(project, selection, behavior, kinds: [.audio]) {
            var out = [Clip]()
            for c in project.tracks[ti].clips {
                let limit = selection.isCursor ? c.range : selection.range
                guard !c.isLocked, c.range.overlaps(limit) else { out.append(c); continue }
                let silences = SilenceDetection.silentRanges(in: c, store: store, thresholdDB: thresholdDB, minDuration: minDuration, limit: limit)
                guard !silences.isEmpty else { out.append(c); continue }
                var pieces = [c]
                for r in silences {
                    pieces = pieces.flatMap { p -> [Clip] in
                        guard p.range.overlaps(r) else { return [p] }
                        if detach {
                            var res = [Clip]()
                            if let l = p.trimmed(to: TimeRange(p.start, r.start)) { res.append(l) }
                            if var rr = p.trimmed(to: TimeRange(r.end, p.end)) { rr.id = UUID(); res.append(rr) }
                            return res
                        }
                        let mid = (r.start + r.end) / 2
                        if let (l, rr) = p.split(at: mid) { return [l, rr] }
                        return [p]
                    }
                }
                out.append(contentsOf: pieces)
            }
            project.tracks[ti].clips = out
        }
    }
}
