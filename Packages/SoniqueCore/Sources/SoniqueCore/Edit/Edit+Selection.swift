import Foundation

/// Selection commands (Select menu) and timeline navigation targets.
public enum SelectionOps {
    public static func selectAll(_ project: Project, _ s: inout Selection) {
        s.setRange(0, max(project.duration, s.end))
        s.trackIDs = Set(project.tracks.map(\.id))
    }

    public static func selectNone(_ s: inout Selection) {
        s.setCursor(s.start)
        s.trackIDs = []
        s.clipIDs = []
        s.labelIDs = []
        s.clearSpectral()
    }

    public static func selectAllTracks(_ project: Project, _ s: inout Selection) {
        s.trackIDs = Set(project.tracks.map(\.id))
    }

    /// Select ▸ All in sync-locked group.
    public static func selectSyncLockGroup(_ project: Project, _ s: inout Selection) {
        var ids = s.trackIDs
        for id in s.trackIDs { ids.formUnion(project.syncLockedTracks(with: id)) }
        s.trackIDs = ids
    }

    /// Selected tracks, or all tracks when none are selected.
    static func scope(_ project: Project, _ s: Selection) -> [Track] {
        let t = project.tracks.filter { s.trackIDs.contains($0.id) }
        return t.isEmpty ? project.tracks : t
    }

    /// Select ▸ Region ▸ Track Start to Cursor.
    public static func selectTrackStartToCursor(_ project: Project, _ s: inout Selection) {
        let start = scope(project, s).map(\.startTime).min() ?? 0
        s.setRange(start, s.start)
    }

    /// Select ▸ Region ▸ Cursor to Track End.
    public static func selectCursorToTrackEnd(_ project: Project, _ s: inout Selection) {
        let end = scope(project, s).map(\.endTime).max() ?? s.end
        s.setRange(s.start, max(end, s.start))
    }

    /// Select ▸ Region ▸ Track Start to End.
    public static func trackStartToEnd(_ project: Project, _ s: inout Selection) {
        let tr = scope(project, s)
        s.setRange(tr.map(\.startTime).min() ?? 0, tr.map(\.endTime).max() ?? 0)
    }

    /// Cursor to track start / end.
    public static func moveCursorToTrackStart(_ project: Project, _ s: inout Selection) {
        s.setCursor(scope(project, s).map(\.startTime).min() ?? 0)
    }

    public static func moveCursorToTrackEnd(_ project: Project, _ s: inout Selection) {
        s.setCursor(scope(project, s).map(\.endTime).max() ?? 0)
    }

    /// Every clip edge in scope (sorted, unique).
    public static func clipBoundaries(_ project: Project, _ s: Selection) -> [Double] {
        var set = Set<Double>()
        for t in scope(project, s) where t.kind == .audio {
            for c in t.clips {
                set.insert(c.start)
                set.insert(c.end)
            }
        }
        return set.sorted()
    }

    public static func nextClipBoundary(_ project: Project, _ s: Selection, after t: Double) -> Double? {
        clipBoundaries(project, s).first { $0 > t + 1e-6 }
    }

    public static func previousClipBoundary(_ project: Project, _ s: Selection, before t: Double) -> Double? {
        clipBoundaries(project, s).last { $0 < t - 1e-6 }
    }

    /// Next/previous label (for ⌥→ / ⌥←): returns the label to select.
    public static func nextLabel(_ project: Project, after t: Double) -> Label? {
        project.tracks.filter { $0.kind == .label }.flatMap(\.labels).sorted { $0.start < $1.start }.first { $0.start > t + 1e-6 }
    }

    public static func previousLabel(_ project: Project, before t: Double) -> Label? {
        project.tracks.filter { $0.kind == .label }.flatMap(\.labels).sorted { $0.start < $1.start }.last { $0.start < t - 1e-6 }
    }

    /// Selects the clip under `t` in `trackID` (double-click).
    public static func selectClip(_ project: Project, _ s: inout Selection, trackID: TrackID, at t: Double) {
        guard let track = project.track(id: trackID), let c = track.clip(at: t) else { return }
        s.setRange(c.start, c.end)
        s.trackIDs = [trackID]
        s.clipIDs = [c.id]
    }

    /// Snaps `t` to the nearest clip edge or label edge (in any track) within `tolerance` seconds.
    public static func snapToEdges(_ project: Project, _ t: Double, tolerance: Double, excluding: Set<ClipID> = []) -> Double? {
        var best: Double?
        var bestD = tolerance
        for tr in project.tracks {
            for c in tr.clips where !excluding.contains(c.id) {
                for e in [c.start, c.end] where abs(e - t) < bestD {
                    best = e
                    bestD = abs(e - t)
                }
            }
            for l in tr.labels {
                for e in [l.start, l.end] where abs(e - t) < bestD {
                    best = e
                    bestD = abs(e - t)
                }
            }
        }
        return best
    }

    /// Nearest zero crossing to `t` in the audio of the scope tracks (Select ▸ Region ▸ Ends to Zero Crossings).
    public static func nearestZeroCrossing(_ project: Project, store: BlockStore, trackIDs: Set<TrackID>, near t: Double, window: Double = 0.01) -> Double {
        var best = t
        var bestScore = Double.infinity
        for tr in project.tracks where tr.kind == .audio && (trackIDs.isEmpty || trackIDs.contains(tr.id)) {
            guard let c = tr.clip(at: t), !c.needsRender(projectRate: project.sampleRate) else { continue }
            let center = c.sourceIndex(at: t)
            let half = Int64(window * c.sampleRate)
            let from = max(c.trimStart, center - half)
            let count = Int(min(c.sourceLength - c.trimEnd, center + half) - from)
            guard count > 2 else { continue }
            var sum = [Float](repeating: 0, count: count)
            for ch in c.channels {
                guard let data = try? SequenceReader(store: store, sequence: ch).read(from: from, count: count) else { continue }
                for i in 0..<count { sum[i] += data[i] }
            }
            for i in 1..<count where (sum[i - 1] <= 0 && sum[i] > 0) || (sum[i - 1] >= 0 && sum[i] < 0) {
                let idx = from + Int64(i)
                let dist = abs(Double(idx - center))
                if dist < bestScore {
                    bestScore = dist
                    best = c.timelineTime(ofSample: Double(idx))
                }
            }
        }
        return best
    }
}
