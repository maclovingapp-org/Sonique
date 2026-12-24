import Accelerate
import Foundation
import SoniqueCore
import SoniqueDSP

/// Combines block summary pyramids into min / max / RMS over arbitrary sample ranges of a
/// sequence.
///
/// *Exact* mode reads raw samples for the ragged ends (< 256 samples each side of every block
/// segment) and uses pyramid entries for the aligned middle, so results equal a brute-force
/// scan. *Fast* mode (used for columns of ≥ 1024 samples) rounds interior column boundaries to
/// the 256-sample grid of each block — adjacent columns round the shared boundary identically,
/// so the columns still partition the samples and no raw reads are needed away from
/// block-reference edges.
struct SummaryCombiner {
    let store: BlockStore
    let sequence: SampleSequence
    let pyramids: PyramidCache
    private let offsets: [Int64]
    /// Blocks and pyramids resolved once per reference (avoids a locked cache lookup per column).
    private let resolved: ResolvedRefs

    init(store: BlockStore, sequence: SampleSequence, pyramids: PyramidCache = .shared) {
        self.store = store
        self.sequence = sequence
        self.pyramids = pyramids
        var o = [Int64]()
        o.reserveCapacity(sequence.blocks.count + 1)
        var acc: Int64 = 0
        for r in sequence.blocks {
            o.append(acc)
            acc += Int64(r.count)
        }
        o.append(acc)
        offsets = o
        resolved = ResolvedRefs(count: sequence.blocks.count)
    }

    var length: Int64 { sequence.length }

    /// Index of the block reference containing sample `pos` (clamped).
    private func refIndex(containing pos: Int64) -> Int {
        var lo = 0, hi = offsets.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if offsets[mid] <= pos { lo = mid } else { hi = mid }
        }
        return lo
    }

    /// Statistics of samples `[a, b)` (clamped to the sequence).
    func stats(from a: Int64, to b: Int64, fast: Bool = false) -> RangeStats {
        stats(from: a, to: b, snapStart: fast, snapEnd: fast)
    }

    /// Statistics of `[a, b)` where each end may be snapped to the summary grid (fast mode).
    /// Columns sharing a boundary must agree on whether it is snapped.
    func stats(from a: Int64, to b: Int64, snapStart: Bool, snapEnd: Bool) -> RangeStats {
        var s = RangeStats()
        accumulate(from: a, to: b, snapStart: snapStart, snapEnd: snapEnd, into: &s)
        return s
    }

    func accumulate(from a0: Int64, to b0: Int64, snapStart: Bool, snapEnd: Bool, into s: inout RangeStats) {
        let a = max(a0, 0), b = min(b0, length)
        guard b > a, !sequence.blocks.isEmpty else { return }
        var ri = refIndex(containing: a)
        var pos = a
        while pos < b, ri < sequence.blocks.count {
            let ref = sequence.blocks[ri]
            let refStart = offsets[ri], refEnd = offsets[ri + 1]
            let segEnd = min(b, refEnd)
            let la = ref.offset + Int(pos - refStart)
            let lb = ref.offset + Int(segEnd - refStart)
            if ref.id.isSilence {
                s.addSilence(lb - la)
            } else {
                accumulateBlock(ri, ref, la, lb, snapStart: snapStart && pos == a, snapEnd: snapEnd && segEnd == b, into: &s)
            }
            pos = segEnd
            ri += 1
        }
    }

    private func accumulateBlock(_ ri: Int, _ ref: BlockRef, _ la: Int, _ lb: Int, snapStart: Bool, snapEnd: Bool, into s: inout RangeStats) {
        guard let block = resolved.block(ri, ref.id, store) else {
            s.addSilence(lb - la)
            return
        }
        let refLo = ref.offset, refHi = ref.offset + ref.count
        let lo = snapStart ? Self.snap(la, refLo, refHi) : la
        // A block file cut short on disk holds less than its range says.
        let hi = min(snapEnd ? Self.snap(lb, refLo, refHi) : lb, block.count)
        guard hi > lo else { return }
        let stride = BlockPyramid.baseStride
        guard hi - lo >= 2 * stride, let pyr = resolved.pyramid(ri, ref.id, block, store, pyramids) else {
            Self.raw(block, lo, hi, &s)
            return
        }
        let f0 = (lo + stride - 1) / stride
        let f1 = hi / stride
        Self.raw(block, lo, f0 * stride, &s)
        pyr.accumulate(level: 0, f0, f1, into: &s)
        Self.raw(block, f1 * stride, hi, &s)
    }

    /// Fast-mode boundary: reference edges stay exact, interior boundaries round to the grid.
    @inline(__always) static func snap(_ x: Int, _ lo: Int, _ hi: Int) -> Int {
        if x == lo || x == hi { return x }
        let stride = BlockPyramid.baseStride
        let r = (x + stride / 2) / stride * stride
        return min(max(r, lo), hi)
    }

    /// Brute-force statistics of `block[lo, hi)` with vDSP.
    @inline(__always) static func raw(_ block: SampleBlock, _ lo: Int, _ hi: Int, _ s: inout RangeStats) {
        let n = min(hi, block.count) - lo
        guard n > 0, lo >= 0 else { return }
        rawStats(block.samples + lo, n, &s)
    }

    @inline(__always) static func rawStats(_ p: UnsafePointer<Float>, _ n: Int, _ s: inout RangeStats) {
        guard n > 0 else { return }
        var mn: Float = 0, mx: Float = 0, sq: Float = 0
        vDSP_minv(p, 1, &mn, vDSP_Length(n))
        vDSP_maxv(p, 1, &mx, vDSP_Length(n))
        vDSP_svesq(p, 1, &sq, vDSP_Length(n))
        s.add(min: mn, max: mx, sumSq: Double(sq), count: n)
    }
}

/// Per-combiner memo of resolved blocks and pyramids (single-threaded use).
final class ResolvedRefs {
    private var blocks: [SampleBlock?]
    private var pyramids: [BlockPyramid?]
    private var failed: [Bool]

    init(count: Int) {
        blocks = Array(repeating: nil, count: count)
        pyramids = Array(repeating: nil, count: count)
        failed = Array(repeating: false, count: count)
    }

    @inline(__always) func block(_ i: Int, _ id: BlockID, _ store: BlockStore) -> SampleBlock? {
        if let b = blocks[i] { return b }
        if failed[i] { return nil }
        let b = try? store.block(id)
        blocks[i] = b
        failed[i] = b == nil
        return b
    }

    @inline(__always) func pyramid(_ i: Int, _ id: BlockID, _ block: SampleBlock, _ store: BlockStore, _ cache: PyramidCache) -> BlockPyramid? {
        if let p = pyramids[i] { return p }
        let p = cache.pyramid(id, store: store, sampleCount: block.count)
        pyramids[i] = p
        return p
    }
}
