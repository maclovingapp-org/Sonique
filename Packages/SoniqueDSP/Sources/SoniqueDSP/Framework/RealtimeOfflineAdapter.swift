import Foundation

/// Runs a `RealtimeProcessor` offline over a selection, compensating its latency so the
/// output lines up sample-for-sample with the input and has the same length.
public final class RealtimeOfflineAdapter: OfflineProcessor {
    private let processor: any RealtimeProcessor
    private let sliceSize = 4096
    private var scratch: [UnsafeMutablePointer<Float>] = []
    private var pointerTable: UnsafeMutablePointer<UnsafeMutablePointer<Float>>?
    private var channelCount = 0
    private var latencyToDrop = 0
    private var framesIn: Int64 = 0
    private var framesOut: Int64 = 0

    public init(_ processor: any RealtimeProcessor) {
        self.processor = processor
    }

    deinit {
        for p in scratch { p.deallocate() }
        pointerTable?.deallocate()
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        channelCount = format.channelCount
        processor.prepare(sampleRate: format.sampleRate, maximumFrames: sliceSize, channelCount: channelCount)
        processor.reset()
        scratch = (0..<channelCount).map { _ in
            let p = UnsafeMutablePointer<Float>.allocate(capacity: sliceSize)
            p.initialize(repeating: 0, count: sliceSize)
            return p
        }
        let table = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: max(channelCount, 1))
        for (i, p) in scratch.enumerated() { (table + i).initialize(to: p) }
        pointerTable = table
        latencyToDrop = processor.latencyFrames
        framesIn = 0
        framesOut = 0
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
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
        // Flush the processor's latency with silence so output length == input length.
        while framesOut < framesIn {
            let n = min(sliceSize, Int(framesIn - framesOut) + latencyToDrop)
            for c in 0..<channelCount { scratch[c].update(repeating: 0, count: n) }
            run(frames: max(n, 1), into: &output)
        }
    }

    private func run(frames n: Int, into output: inout AudioOutput) {
        guard let table = pointerTable else { return }
        processor.process(UnsafePointer(table), channelCount: channelCount, frameCount: n)
        var start = 0
        if latencyToDrop > 0 {
            start = min(latencyToDrop, n)
            latencyToDrop -= start
        }
        let remainingAllowed = Int(framesIn - framesOut)
        let count = min(n - start, max(remainingAllowed, 0))
        guard count > 0 else { return }
        for c in 0..<channelCount {
            output.append(channel: c, UnsafeBufferPointer(start: scratch[c] + start, count: count))
        }
        framesOut += Int64(count)
    }
}
