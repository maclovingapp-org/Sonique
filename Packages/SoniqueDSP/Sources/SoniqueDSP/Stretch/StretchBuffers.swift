import Accelerate
import Foundation

/// Helpers shared by the creative effects family (time/pitch, delay/reverb, modulation,
/// special, spectral and vocal effects).
public enum CreativeKit {}

extension CreativeKit {
    /// Growable multichannel input history addressed by absolute frame index.
    ///
    /// Frames before 0 and (once `ended`) at or after `total` read as silence, which gives the
    /// frame-based engines their implicit zero padding at both ends.
    final class InputHistory {
        private(set) var channels: [[Float]]
        /// Absolute index of `channels[c][head]`.
        private(set) var origin = 0
        private var head = 0
        /// Frames appended so far.
        private(set) var total = 0
        var ended = false

        init(channelCount: Int) {
            channels = Array(repeating: [], count: max(channelCount, 1))
        }

        var channelCount: Int { channels.count }

        func append(_ input: [UnsafeBufferPointer<Float>], count: Int) {
            guard count > 0 else { return }
            for c in 0..<channels.count {
                let src = input[min(c, input.count - 1)]
                channels[c].append(contentsOf: UnsafeBufferPointer(start: src.base, count: count))
            }
            total += count
        }

        /// Frames that can be read without implicit end padding.
        func isAvailable(through end: Int) -> Bool { ended || end <= total }

        /// Copies `count` frames starting at absolute `start` into `dst` (zero outside the data).
        func read(channel c: Int, from start: Int, count: Int, into dst: UnsafeMutablePointer<Float>) {
            let lo = max(start, origin)
            let hi = min(start + count, total)
            if hi <= lo {
                dst.update(repeating: 0, count: count)
                return
            }
            let before = lo - start
            if before > 0 { dst.update(repeating: 0, count: before) }
            channels[c].withBase { src in
                (dst + before).update(from: src + head + (lo - origin), count: hi - lo)
            }
            let after = start + count - hi
            if after > 0 { (dst + (hi - start)).update(repeating: 0, count: after) }
        }

        /// Reads the average of all channels (used for alignment searches).
        func readMono(from start: Int, count: Int, into dst: UnsafeMutablePointer<Float>, scratch: UnsafeMutablePointer<Float>) {
            read(channel: 0, from: start, count: count, into: dst)
            guard channels.count > 1 else { return }
            for c in 1..<channels.count {
                read(channel: c, from: start, count: count, into: scratch)
                vDSP_vadd(dst, 1, scratch, 1, dst, 1, vDSP_Length(count))
            }
            VectorOps.scale(dst, count, by: 1 / Float(channels.count))
        }

        /// Forgets frames before absolute index `position`.
        func discard(before position: Int) {
            let drop = min(position, total) - origin
            guard drop > 0 else { return }
            head += drop
            origin += drop
            // Compact lazily so discarding stays amortized O(1).
            if head >= 65_536 && head * 2 >= channels[0].count {
                for c in channels.indices { channels[c].removeFirst(head) }
                head = 0
            }
        }
    }

    /// Weighted overlap-add accumulator addressed by absolute output frame.
    final class OverlapAdder {
        private var accum: [[Float]]
        /// Absolute index of `accum[c][0]`; everything before it has been emitted or dropped.
        private(set) var emitted: Int
        private let gain: Float

        /// - Parameters:
        ///   - firstFrame: absolute index of the first frame to emit (output before it is dropped).
        ///   - gain: scale applied when emitting (1 / Σw² for WOLA).
        init(channelCount: Int, firstFrame: Int = 0, gain: Float) {
            accum = Array(repeating: [], count: max(channelCount, 1))
            emitted = firstFrame
            self.gain = gain
        }

        /// Adds `count` frames of `channel` starting at absolute output index `start`.
        func add(channel c: Int, at start: Int, _ src: UnsafePointer<Float>, count: Int) {
            let skip = max(emitted - start, 0)
            guard skip < count else { return }
            let offset = start + skip - emitted
            let needed = offset + count - skip
            if accum[c].count < needed { accum[c].append(contentsOf: repeatElement(0, count: needed - accum[c].count)) }
            accum[c].withMutableBase { dst in
                vDSP_vadd(dst + offset, 1, src + skip, 1, dst + offset, 1, vDSP_Length(count - skip))
            }
        }

        /// Moves every frame before absolute index `end` to `out` (scaled by `gain`).
        func emit(upTo end: Int, into out: inout [[Float]]) {
            let n = end - emitted
            guard n > 0 else { return }
            for c in accum.indices {
                if accum[c].count < n { accum[c].append(contentsOf: repeatElement(0, count: n - accum[c].count)) }
                let start = out[c].count
                out[c].append(contentsOf: repeatElement(0, count: n))
                out[c].withMutableBase { dst in
                    accum[c].withBase { src in
                        var g = gain
                        vDSP_vsmul(src, 1, &g, dst + start, 1, vDSP_Length(n))
                    }
                }
                accum[c].removeFirst(n)
            }
            emitted = end
        }

        /// Absolute index one past the last frame written so far.
        var writtenEnd: Int { emitted + (accum.map(\.count).max() ?? 0) }
    }
}

extension CreativeKit {
    /// Wraps an angle to (−π, π].
    @inline(__always)
    static func princarg(_ x: Double) -> Double {
        x - 2 * Double.pi * (x / (2 * Double.pi)).rounded()
    }

    /// Copies whole planar buffers out of a chunk.
    static func copy(_ chunk: AudioChunk, channelCount: Int) -> [[Float]] {
        (0..<channelCount).map { c in Array(chunk.channels[min(c, chunk.channels.count - 1)].prefix(chunk.frameCount)) }
    }
}

extension CreativeKit {
    /// Queues planar output and releases it without ever exceeding a running frame limit, so
    /// length-changing effects can stream while guaranteeing an exact final length.
    struct OutputGate {
        private var queue: [[Float]]
        private var head = 0
        private(set) var emitted = 0

        init(channelCount: Int) {
            queue = Array(repeating: [], count: max(channelCount, 1))
        }

        mutating func push(channel c: Int, _ samples: [Float]) { queue[c].append(contentsOf: samples) }

        /// Emits queued frames while `emitted < limit`.
        mutating func emit(limit: Int, into output: inout AudioOutput) {
            let available = (queue.map(\.count).min() ?? 0) - head
            let n = min(available, limit - emitted)
            if n > 0 {
                for c in queue.indices {
                    queue[c].withUnsafeBufferPointer { output.append(channel: c, UnsafeBufferPointer(rebasing: $0[head..<(head + n)])) }
                }
                head += n
                emitted += n
            }
            if head > 262_144 {
                for c in queue.indices { queue[c].removeFirst(min(head, queue[c].count)) }
                head = 0
            }
        }

        /// Emits up to `length` and zero-pads so exactly `length` frames have been emitted.
        mutating func finish(length: Int, into output: inout AudioOutput) {
            emit(limit: length, into: &output)
            let missing = length - emitted
            guard missing > 0 else { return }
            let zeros = [Float](repeating: 0, count: missing)
            for c in queue.indices { output.append(channel: c, zeros) }
            emitted = length
        }
    }
}
