import Foundation

/// Resolves overlapping clips on one track into audible regions.
///
/// Clips later in the track's array are on top. Where a clip is covered by a higher clip it
/// is hidden ("topmost wins"), except when the higher clip has `crossfadeOverlaps` set and
/// the two clips overlap only partially (neither contains the other): then both stay audible
/// across the overlap with an equal-power crossfade from the earlier-starting clip to the
/// later-starting one. A clip fully inside another is always resolved topmost-wins.
enum OverlapResolver {
    struct ClipSpan: Equatable {
        var start: Int64
        var end: Int64
        var crossfade: Bool
    }

    struct Region: Equatable {
        var clip: Int
        var start: Int64
        var end: Int64
        var rampA: CrossfadeRamp
        var rampB: CrossfadeRamp
    }

    static func resolve(_ clips: [ClipSpan]) -> [Region] {
        let n = clips.count
        var visible: [[(Int64, Int64)]] = clips.map { $0.end > $0.start ? [($0.start, $0.end)] : [] }
        var ramps = [[CrossfadeRamp]](repeating: [], count: n)
        for i in 0..<n where !visible[i].isEmpty {
            let lo = clips[i]
            for j in (i + 1)..<max(n, i + 1) {
                let hi = clips[j]
                guard hi.end > hi.start else { continue }
                let o0 = max(lo.start, hi.start), o1 = min(lo.end, hi.end)
                guard o1 > o0 else { continue }
                let hiContainsLo = hi.start <= lo.start && hi.end >= lo.end
                let loContainsHi = lo.start <= hi.start && lo.end >= hi.end
                if hi.crossfade && !hiContainsLo && !loContainsHi {
                    if hi.start > lo.start {
                        ramps[i].append(CrossfadeRamp(kind: .fadeOut, start: o0, end: o1))
                        ramps[j].append(CrossfadeRamp(kind: .fadeIn, start: o0, end: o1))
                    } else {
                        ramps[i].append(CrossfadeRamp(kind: .fadeIn, start: o0, end: o1))
                        ramps[j].append(CrossfadeRamp(kind: .fadeOut, start: o0, end: o1))
                    }
                } else {
                    visible[i] = subtract(visible[i], hi.start, hi.end)
                }
            }
        }
        var regions = [Region]()
        for i in 0..<n {
            for (a, b) in visible[i] {
                regions.append(contentsOf: split(clip: i, a, b, ramps: ramps[i]))
            }
        }
        regions.sort { ($0.start, $0.clip) < ($1.start, $1.clip) }
        return regions
    }

    private static func subtract(_ intervals: [(Int64, Int64)], _ s: Int64, _ e: Int64) -> [(Int64, Int64)] {
        var out = [(Int64, Int64)]()
        for (a, b) in intervals {
            if e <= a || s >= b {
                out.append((a, b))
                continue
            }
            if s > a { out.append((a, s)) }
            if e < b { out.append((e, b)) }
        }
        return out
    }

    private static func split(clip: Int, _ a: Int64, _ b: Int64, ramps: [CrossfadeRamp]) -> [Region] {
        let relevant = ramps.filter { $0.end > a && $0.start < b }
        guard !relevant.isEmpty else { return [Region(clip: clip, start: a, end: b, rampA: .none, rampB: .none)] }
        var cuts = Set<Int64>([a, b])
        for r in relevant {
            if r.start > a && r.start < b { cuts.insert(r.start) }
            if r.end > a && r.end < b { cuts.insert(r.end) }
        }
        let sorted = cuts.sorted()
        var out = [Region]()
        for k in 0..<(sorted.count - 1) {
            let s = sorted[k], e = sorted[k + 1]
            let covering = relevant.filter { $0.start <= s && $0.end >= e }
            out.append(Region(
                clip: clip, start: s, end: e,
                rampA: covering.count > 0 ? covering[0] : .none,
                rampB: covering.count > 1 ? covering[1] : .none))
        }
        return out
    }
}

extension CrossfadeRamp: Equatable {
    static func == (a: CrossfadeRamp, b: CrossfadeRamp) -> Bool {
        a.kind == b.kind && a.start == b.start && a.end == b.end
    }
}
