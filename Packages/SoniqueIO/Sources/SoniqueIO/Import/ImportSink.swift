import Foundation
import SoniqueCore
import SoniqueDSP

/// Receives decoded planar audio from any decoder, converts the sample rate if requested,
/// streams it into one `SequenceWriter` per channel and reports throttled progress.
final class ImportSink {
    static let maxChannels = 8

    let store: BlockStore
    let channelCount: Int
    let sourceRate: Double
    let outputRate: Double
    private let writers: [SequenceWriter]
    private let resampler: SampleRateConverter?
    private let progress: (@Sendable (ImportProgress) -> Void)?
    private let cancel: CancellationFlag?
    /// Expected source frames (0 if unknown); drives `fraction`.
    var expectedSourceFrames: Int64
    private(set) var sourceFramesConsumed: Int64 = 0
    private var lastReport = ContinuousClock.now
    private var lastReportedBlocks = 0
    private let reportInterval = Duration.milliseconds(50)

    init(store: BlockStore, channels: Int, sourceRate: Double, targetRate: Double?, expectedFrames: Int64,
         highQuality: Bool = true, cancel: CancellationFlag? = nil, progress: (@Sendable (ImportProgress) -> Void)? = nil) throws {
        guard channels > 0 else { throw SoniqueIOError.corrupt("no audio channels") }
        // Below 100 Hz or above 10 MHz the header is wrong, and converting would make a file hundreds of times larger.
        guard (100...10_000_000).contains(sourceRate) else { throw SoniqueIOError.corrupt("invalid sample rate") }
        self.store = store
        channelCount = min(channels, ImportSink.maxChannels)
        self.sourceRate = sourceRate
        let out = targetRate ?? sourceRate
        outputRate = out
        writers = (0..<channelCount).map { _ in SequenceWriter(store: store) }
        resampler = abs(out - sourceRate) > 1e-6
            ? try SampleRateConverter(channels: channelCount, inputRate: sourceRate, outputRate: out, highQuality: highQuality)
            : nil
        self.progress = progress
        self.cancel = cancel
        expectedSourceFrames = expectedFrames
    }

    /// Appends `frames` samples per channel. Extra source channels beyond 8 are dropped.
    func append(_ channels: [UnsafePointer<Float>], frames: Int) throws {
        guard frames > 0 else { return }
        try cancel?.check()
        let used = Array(channels.prefix(channelCount))
        sourceFramesConsumed += Int64(frames)
        if let resampler {
            try resampler.process(used, frames: frames) { out, n in try write(out, frames: n) }
        } else {
            try write(used.map { UnsafeBufferPointer(start: $0, count: frames) }, frames: frames)
        }
        report(force: false)
    }

    /// Appends planar arrays (convenience for decoders producing arrays).
    func append(_ channels: [[Float]], frames: Int) throws {
        try withPointers(channels) { try append($0, frames: frames) }
    }

    private func write(_ buffers: [UnsafeBufferPointer<Float>], frames: Int) throws {
        // Float files can hold NaN or infinity. One such sample would silence filters and spoil levels
        // downstream, so it becomes silence here. The sum finds them cheaply; clean audio is never copied.
        if buffers.contains(where: { !VectorOps.isFinite($0.base, frames) }) {
            let clean = buffers.map { b in b[0..<frames].map { $0.isFinite ? $0 : 0 } }
            try withPointers(clean) { try commit($0.map { UnsafeBufferPointer(start: $0, count: frames) }, frames: frames) }
        } else {
            try commit(buffers, frames: frames)
        }
    }

    private func commit(_ buffers: [UnsafeBufferPointer<Float>], frames: Int) throws {
        if writers.count == 1 {
            try writers[0].append(UnsafeBufferPointer(rebasing: buffers[0][0..<frames]))
            return
        }
        let pending = Int(writers[0].length - writers[0].sequence.length)
        let room = BlockStore.maxBlockSamples - pending
        // Appends that complete a block hash and store it; do that for all channels in parallel,
        // unless two channels would store the identical block at the same moment (dual mono):
        // concurrent writes of one content-addressed block must not race, so those go one by one.
        if frames >= room && (frames > BlockStore.maxBlockSamples || !hasDuplicateBlocks(buffers, pending: pending, room: room)) {
            let errors = ErrorBox()
            let ws = writers
            parallelFor(ws.count) { c in
                do { try ws[c].append(UnsafeBufferPointer(rebasing: buffers[c][0..<frames])) } catch { errors.set(error) }
            }
            if let e = errors.error { throw e }
        } else {
            for (c, w) in writers.enumerated() { try w.append(UnsafeBufferPointer(rebasing: buffers[c][0..<frames])) }
        }
    }

    /// Whether any two channels' next blocks (pending samples + the first `room` new samples) are bitwise equal.
    private func hasDuplicateBlocks(_ buffers: [UnsafeBufferPointer<Float>], pending: Int, room: Int) -> Bool {
        let pendingSamples = writers.map(\.pendingSamples)
        for a in 0..<writers.count {
            for b in (a + 1)..<writers.count {
                let samePending = pendingSamples[a].withUnsafeBytes { x in pendingSamples[b].withUnsafeBytes { y in memcmp(x.base, y.base, x.count) == 0 } }
                if samePending && memcmp(buffers[a].base, buffers[b].base, room * 4) == 0 { return true }
            }
        }
        return false
    }

    /// Flushes everything and returns the finished sequences.
    func finish() throws -> [SampleSequence] {
        if let resampler {
            try resampler.finish { out, n in try write(out, frames: n) }
        }
        // The final partial blocks are written one channel at a time (identical tails must not race).
        let results = try writers.map { try $0.finish() }
        progress?(ImportProgress(fraction: 1, partialChannels: results))
        return results
    }

    private func report(force: Bool) {
        guard let progress else { return }
        let blocks = writers.first?.sequence.blocks.count ?? 0
        let now = ContinuousClock.now
        guard force || blocks != lastReportedBlocks || now - lastReport >= reportInterval else { return }
        lastReport = now
        lastReportedBlocks = blocks
        let fraction = expectedSourceFrames > 0 ? min(0.999, Double(sourceFramesConsumed) / Double(expectedSourceFrames)) : 0
        progress(ImportProgress(fraction: fraction, partialChannels: writers.map(\.sequence)))
    }
}

/// Collects the first error thrown from concurrent work.
final class ErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (any Error)?

    var error: (any Error)? { lock.withLock { stored } }
    func set(_ e: any Error) { lock.withLock { if stored == nil { stored = e } } }
}

/// Wraps a value whose cross-thread use is externally synchronised (disjoint indices per thread).
struct UncheckedSendable<T>: @unchecked Sendable {
    let value: T
}

/// `DispatchQueue.concurrentPerform` for bodies that touch disjoint per-index state.
func parallelFor(_ iterations: Int, _ body: (Int) -> Void) {
    guard iterations > 1 else {
        if iterations == 1 { body(0) }
        return
    }
    withoutActuallyEscaping(body) { escaping in
        let box = UncheckedSendable(value: escaping)
        DispatchQueue.concurrentPerform(iterations: iterations) { box.value($0) }
    }
}

/// Calls `body` with stable pointers to each array's storage.
func withPointers<R>(_ arrays: [[Float]], _ body: ([UnsafePointer<Float>]) throws -> R) rethrows -> R {
    var pointers: [UnsafePointer<Float>] = []
    pointers.reserveCapacity(arrays.count)
    func recurse(_ i: Int) throws -> R {
        if i == arrays.count { return try body(pointers) }
        return try arrays[i].withUnsafeBufferPointer { buf in
            pointers.append(buf.base)
            return try recurse(i + 1)
        }
    }
    return try recurse(0)
}
