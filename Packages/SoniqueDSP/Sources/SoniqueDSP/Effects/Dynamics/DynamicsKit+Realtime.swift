import Foundation
import Synchronization

extension DynamicsKit {
    /// Runs a `RealtimeProcessor` as a destructive (offline) effect.
    ///
    /// Output is latency-compensated and exactly as long as the input, for any chunk size
    /// the host uses. Family-A descriptors use this instead of the framework's generic
    /// adapter so that chunks larger than the internal slice and processors that report
    /// latency are handled sample-exactly.
    public final class RealtimeRenderer: OfflineProcessor {
        public let processor: any RealtimeProcessor
        private let sliceSize: Int
        private var scratch: [UnsafeMutablePointer<Float>] = []
        private var table: UnsafeMutablePointer<UnsafeMutablePointer<Float>>?
        private var channelCount = 0
        private var latencyToDrop = 0
        private var framesIn: Int64 = 0
        private var framesOut: Int64 = 0

        public init(_ processor: any RealtimeProcessor, sliceSize: Int = 4096) {
            self.processor = processor
            self.sliceSize = max(sliceSize, 1)
        }

        deinit { release() }

        private func release() {
            for p in scratch { p.deallocate() }
            scratch = []
            table?.deallocate()
            table = nil
        }

        public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
            release()
            channelCount = max(format.channelCount, 1)
            processor.prepare(sampleRate: format.sampleRate, maximumFrames: sliceSize, channelCount: channelCount)
            processor.reset()
            scratch = (0..<channelCount).map { _ in
                let p = UnsafeMutablePointer<Float>.allocate(capacity: sliceSize)
                p.initialize(repeating: 0, count: sliceSize)
                return p
            }
            let t = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: channelCount)
            for (i, p) in scratch.enumerated() { (t + i).initialize(to: p) }
            table = t
            latencyToDrop = processor.latencyFrames
            framesIn = 0
            framesOut = 0
        }

        public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
            guard !chunk.channels.isEmpty else { return }
            var offset = 0
            while offset < chunk.frameCount {
                let n = min(sliceSize, chunk.frameCount - offset)
                for c in 0..<channelCount {
                    let src = chunk.channels[min(c, chunk.channels.count - 1)]
                    scratch[c].update(from: src.base + offset, count: n)
                }
                framesIn += Int64(n)
                run(frames: n, into: &output)
                offset += n
            }
        }

        public func finish(into output: inout AudioOutput) throws {
            while framesOut < framesIn {
                let n = min(sliceSize, Int(framesIn - framesOut) + latencyToDrop)
                for c in 0..<channelCount { scratch[c].update(repeating: 0, count: n) }
                run(frames: max(n, 1), into: &output)
            }
        }

        private func run(frames n: Int, into output: inout AudioOutput) {
            guard let table else { return }
            processor.process(UnsafePointer(table), channelCount: channelCount, frameCount: n)
            var start = 0
            if latencyToDrop > 0 {
                start = min(latencyToDrop, n)
                latencyToDrop -= start
            }
            let count = min(n - start, Int(max(framesIn - framesOut, 0)))
            guard count > 0 else { return }
            for c in 0..<output.channelCount {
                output.append(channel: c, UnsafeBufferPointer(start: scratch[min(c, channelCount - 1)] + start, count: count))
            }
            framesOut += Int64(count)
        }
    }
}

extension DynamicsKit {
    /// Lock-free hand-over of one of two preallocated slots from a (single) writer thread to
    /// the audio thread.
    ///
    /// The writer fills the inactive slot and marks it pending; the audio thread switches to
    /// it at its next block. Active index and state share one atomic word, so the writer can
    /// never target the slot the reader is switching to.
    public final class SlotExchange: @unchecked Sendable {
        // bit 0: active slot; bits 1…: 0 = idle, 1 = pending, 2 = writer busy.
        private let word = Atomic<Int>(0)

        public init() {}

        /// Runs `body` with the index of the inactive slot, then publishes it.
        public func write(_ body: (Int) -> Void) {
            var current = word.load(ordering: .acquiring)
            while true {
                if current >> 1 == 2 {
                    current = word.load(ordering: .acquiring)
                    continue
                }
                let (exchanged, original) = word.compareExchange(expected: current, desired: (current & 1) | 4, ordering: .acquiringAndReleasing)
                if exchanged { break }
                current = original
            }
            let active = current & 1
            body(1 - active)
            word.store(active | 2, ordering: .releasing)
        }

        /// Audio thread: the slot to use for this block (switches to a pending slot first).
        @inline(__always)
        public func readerSlot() -> Int {
            let w = word.load(ordering: .acquiring)
            if w >> 1 == 1 {
                let next = 1 - (w & 1)
                if word.compareExchange(expected: w, desired: next, ordering: .acquiringAndReleasing).exchanged {
                    return next
                }
            }
            return word.load(ordering: .acquiring) & 1
        }
    }
}
