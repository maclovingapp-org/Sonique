import Foundation
import SoniqueDSP

/// Streams samples into blocks for one channel (import, recording, effect rendering).
///
/// Not thread-safe: use from a single writer thread.
public final class SequenceWriter {
    public let store: BlockStore
    public private(set) var sequence = SampleSequence()
    private var pending: [Float] = []

    public init(store: BlockStore) {
        self.store = store
        pending.reserveCapacity(BlockStore.maxBlockSamples)
    }

    /// Total samples appended so far (flushed + pending).
    public var length: Int64 { sequence.length + Int64(pending.count) }

    public func append(_ samples: UnsafeBufferPointer<Float>) throws {
        var pos = 0
        while pos < samples.count {
            let room = BlockStore.maxBlockSamples - pending.count
            let n = min(room, samples.count - pos)
            pending.append(contentsOf: UnsafeBufferPointer(rebasing: samples[pos..<(pos + n)]))
            pos += n
            if pending.count == BlockStore.maxBlockSamples { try flush() }
        }
    }

    public func append(_ samples: [Float]) throws {
        try samples.withUnsafeBufferPointer { try append($0) }
    }

    /// Writes any pending samples as a (possibly short) block.
    /// Recording calls this every few seconds so a crash loses at most that much audio.
    public func flush() throws {
        guard !pending.isEmpty else { return }
        let ref = try pending.withUnsafeBufferPointer { try store.writeBlock($0) }
        sequence.append(ref)
        pending.removeAll(keepingCapacity: true)
    }

    /// Flushes and returns the finished sequence.
    public func finish() throws -> SampleSequence {
        try flush()
        return sequence
    }

    /// Samples not yet flushed (for live waveform drawing while recording).
    public var pendingSamples: [Float] { pending }
}

/// Random-access reader over a sequence. Silence ranges read as zeros.
public struct SequenceReader: Sendable {
    public let store: BlockStore
    public let sequence: SampleSequence
    private let offsets: [Int64]

    public init(store: BlockStore, sequence: SampleSequence) {
        self.store = store
        self.sequence = sequence
        var o = [Int64]()
        o.reserveCapacity(sequence.blocks.count + 1)
        var acc: Int64 = 0
        for r in sequence.blocks {
            o.append(acc)
            acc += Int64(r.count)
        }
        o.append(acc)
        offsets = o
    }

    public var length: Int64 { sequence.length }

    /// Index of the block ref containing sample `pos`.
    func refIndex(containing pos: Int64) -> Int {
        var lo = 0, hi = offsets.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if offsets[mid] <= pos { lo = mid } else { hi = mid }
        }
        return lo
    }

    /// Reads `count` samples starting at `start` into `out`; out-of-range samples are zero.
    public func read(from start: Int64, count: Int, into out: UnsafeMutablePointer<Float>) throws {
        guard count > 0 else { return }
        var written = 0
        var pos = start
        // Leading out-of-range.
        if pos < 0 {
            let n = Int(min(Int64(count), -pos))
            out.update(repeating: 0, count: n)
            written += n
            pos += Int64(n)
        }
        while written < count {
            if pos >= sequence.length {
                (out + written).update(repeating: 0, count: count - written)
                return
            }
            let ri = refIndex(containing: pos)
            let ref = sequence.blocks[ri]
            let within = Int(pos - offsets[ri])
            let n = min(ref.count - within, count - written)
            if ref.id.isSilence {
                (out + written).update(repeating: 0, count: n)
            } else {
                let b = try store.block(ref.id)
                // A block file cut short on disk must not be read past its end.
                guard ref.offset >= 0, ref.offset + ref.count <= b.count else { throw BlockStoreError.damagedBlock(ref.id) }
                (out + written).update(from: b.samples + ref.offset + within, count: n)
            }
            written += n
            pos += Int64(n)
        }
    }

    /// Convenience returning an array.
    public func read(from start: Int64, count: Int) throws -> [Float] {
        var a = [Float](repeating: 0, count: count)
        try a.withUnsafeMutableBufferPointer { try read(from: start, count: count, into: $0.base) }
        return a
    }

    /// Reads the whole sequence (small sequences / tests only).
    public func readAll() throws -> [Float] { try read(from: 0, count: Int(sequence.length)) }

    /// Summary entries covering `[start, start+count)` at the finest level with stride ≥ `samplesPerEntry`.
    /// Used by the waveform renderer; silence yields zero entries.
    public func summary(from start: Int64, count: Int64, samplesPerPoint: Double, points: Int, into out: UnsafeMutablePointer<SummaryEntry>) {
        out.update(repeating: .zero, count: points)
        guard points > 0, samplesPerPoint > 0 else { return }
        let useCoarse = samplesPerPoint >= Double(BlockSummary.coarseStride)
        let stride = useCoarse ? BlockSummary.coarseStride : BlockSummary.fineStride
        var sumSq = [Double](repeating: 0, count: points)
        var sumN = [Double](repeating: 0, count: points)
        var initialized = [Bool](repeating: false, count: points)
        let end = min(start + count, sequence.length)
        var pos = max(start, 0)
        while pos < end {
            let ri = refIndex(containing: pos)
            let ref = sequence.blocks[ri]
            let refStart = offsets[ri]
            let refEnd = offsets[ri + 1]
            if ref.id.isSilence {
                pos = refEnd
                continue
            }
            guard let s = try? store.summary(ref.id) else {
                pos = refEnd
                continue
            }
            let entries = useCoarse ? s.coarse : s.fine
            // Iterate entries overlapping [pos, min(end, refEnd)).
            let segEnd = min(end, refEnd)
            var e = (Int(pos - refStart) + ref.offset) / stride
            while true {
                let entryBlockStart = e * stride
                let entryTimelineStart = refStart + Int64(entryBlockStart - ref.offset)
                if entryTimelineStart >= segEnd || e >= entries.count { break }
                let entry = entries[e]
                let p = Int(Double(max(entryTimelineStart, start) - start) / samplesPerPoint)
                if p >= 0 && p < points {
                    if initialized[p] {
                        out[p].min = min(out[p].min, entry.min)
                        out[p].max = max(out[p].max, entry.max)
                    } else {
                        out[p].min = entry.min
                        out[p].max = entry.max
                        initialized[p] = true
                    }
                    sumSq[p] += Double(entry.rms * entry.rms)
                    sumN[p] += 1
                }
                e += 1
            }
            pos = segEnd
        }
        for p in 0..<points where sumN[p] > 0 { out[p].rms = Float((sumSq[p] / sumN[p]).squareRoot()) }
    }
}
