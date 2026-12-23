import Foundation
import SoniqueCore
import Synchronization

/// Running min / max / sum-of-squares over a set of samples; merges exactly.
struct RangeStats: Sendable, Equatable {
    var min: Float = .infinity
    var max: Float = -.infinity
    var sumSq: Double = 0
    var count: Int = 0

    @inline(__always) mutating func add(min mn: Float, max mx: Float, sumSq s: Double, count n: Int) {
        guard n > 0 else { return }
        if mn < min { min = mn }
        if mx > max { max = mx }
        sumSq += s
        count += n
    }

    @inline(__always) mutating func merge(_ o: RangeStats) { add(min: o.min, max: o.max, sumSq: o.sumSq, count: o.count) }

    /// `count` zero samples.
    @inline(__always) mutating func addSilence(_ n: Int) { add(min: 0, max: 0, sumSq: 0, count: n) }

    var rms: Float { count > 0 ? Float((sumSq / Double(count)).squareRoot()) : 0 }
    var column: WaveColumn { count > 0 ? WaveColumn(min: min, max: max, rms: rms, count: Int32(clamping: count)) : .empty }
}

/// One waveform column: min / max / RMS of the samples it covers (count 0 = no audio).
public struct WaveColumn: Sendable, Hashable {
    public var min: Float
    public var max: Float
    public var rms: Float
    public var count: Int32

    public init(min: Float, max: Float, rms: Float, count: Int32) {
        self.min = min
        self.max = max
        self.rms = rms
        self.count = count
    }

    public static let empty = WaveColumn(min: 0, max: 0, rms: 0, count: 0)

    var stats: RangeStats {
        count > 0 ? RangeStats(min: min, max: max, sumSq: Double(rms) * Double(rms) * Double(count), count: Int(count)) : RangeStats()
    }
}

/// Five-level min/max/Σx² pyramid for one block with strides 256, 1024, 4096, 16 384 and
/// 65 536 samples — the stored `BlockSummary` fine level plus derived ×4 levels, so any range
/// combines from at most a handful of entries per level.
final class BlockPyramid: Sendable {
    static let baseStride = BlockSummary.fineStride
    static let levelCount = 5
    static let branching = 4

    let sampleCount: Int
    let mins: [[Float]]
    let maxs: [[Float]]
    let sumSqs: [[Float]]

    init(summary: BlockSummary, sampleCount: Int) {
        self.sampleCount = sampleCount
        let fine = summary.fine
        var mn = [Float](repeating: 0, count: fine.count)
        var mx = mn, sq = mn
        for (i, e) in fine.enumerated() {
            let n = Swift.min(Self.baseStride, sampleCount - i * Self.baseStride)
            mn[i] = e.min
            mx[i] = e.max
            sq[i] = e.rms * e.rms * Float(Swift.max(n, 0))
        }
        var levelsMin = [mn], levelsMax = [mx], levelsSq = [sq]
        for _ in 1..<Self.levelCount {
            let pm = levelsMin[levelsMin.count - 1], px = levelsMax[levelsMax.count - 1], ps = levelsSq[levelsSq.count - 1]
            let n = (pm.count + Self.branching - 1) / Self.branching
            var nm = [Float](repeating: .infinity, count: n)
            var nx = [Float](repeating: -.infinity, count: n)
            var ns = [Float](repeating: 0, count: n)
            for i in 0..<pm.count {
                let j = i / Self.branching
                nm[j] = Swift.min(nm[j], pm[i])
                nx[j] = Swift.max(nx[j], px[i])
                ns[j] += ps[i]
            }
            levelsMin.append(nm)
            levelsMax.append(nx)
            levelsSq.append(ns)
        }
        mins = levelsMin
        maxs = levelsMax
        sumSqs = levelsSq
    }

    /// Samples per entry at `level`.
    @inline(__always) static func stride(level: Int) -> Int { baseStride << (2 * level) }

    var byteSize: Int { mins.reduce(0) { $0 + $1.count } * 12 }

    /// Adds full entries `[lo, hi)` of `level`, climbing levels for the aligned middle part.
    func accumulate(level: Int, _ lo: Int, _ hi: Int, into s: inout RangeStats) {
        guard hi > lo else { return }
        if level == Self.levelCount - 1 || hi - lo < 2 * Self.branching {
            addEntries(level, lo, hi, &s)
            return
        }
        let upLo = (lo + Self.branching - 1) / Self.branching
        let upHi = hi / Self.branching
        addEntries(level, lo, upLo * Self.branching, &s)
        addEntries(level, upHi * Self.branching, hi, &s)
        accumulate(level: level + 1, upLo, upHi, into: &s)
    }

    @inline(__always) private func addEntries(_ level: Int, _ lo: Int, _ hi: Int, _ s: inout RangeStats) {
        let mn = mins[level], mx = maxs[level], sq = sumSqs[level]
        let stride = Self.stride(level: level)
        var i = lo
        while i < hi {
            let n = Swift.min(stride, sampleCount - i * stride)
            s.add(min: mn[i], max: mx[i], sumSq: Double(sq[i]), count: n)
            i += 1
        }
    }
}

/// Process-wide LRU cache of block pyramids, bounded by bytes.
final class PyramidCache: Sendable {
    static let shared = PyramidCache(byteLimit: 48 << 20)

    private struct State {
        var entries: [BlockID: (pyramid: BlockPyramid, lastUse: UInt64)] = [:]
        var bytes = 0
        var clock: UInt64 = 0
    }

    private let state = Mutex(State())
    let byteLimit: Int

    init(byteLimit: Int) { self.byteLimit = byteLimit }

    /// The pyramid of a stored (non-silent) block, derived from its summary on first use.
    func pyramid(_ id: BlockID, store: BlockStore, sampleCount: Int) -> BlockPyramid? {
        let hit = state.withLock { s -> BlockPyramid? in
            s.clock &+= 1
            guard let e = s.entries[id] else { return nil }
            s.entries[id] = (e.pyramid, s.clock)
            return e.pyramid
        }
        if let hit { return hit }
        guard let summary = try? store.summary(id) else { return nil }
        let p = BlockPyramid(summary: summary, sampleCount: sampleCount)
        state.withLock { s in
            s.clock &+= 1
            if s.entries[id] == nil { s.bytes += p.byteSize }
            s.entries[id] = (p, s.clock)
            if s.bytes > byteLimit { Self.evict(&s, toBytes: byteLimit * 3 / 4) }
        }
        return p
    }

    /// Drops least-recently-used entries until at most `bytes` remain.
    func trim(toBytes bytes: Int) { state.withLock { Self.evict(&$0, toBytes: bytes) } }

    private static func evict(_ s: inout State, toBytes limit: Int) {
        guard s.bytes > limit else { return }
        let ordered = s.entries.sorted { $0.value.lastUse < $1.value.lastUse }
        for (id, e) in ordered where s.bytes > limit {
            s.entries[id] = nil
            s.bytes -= e.pyramid.byteSize
        }
    }
}
