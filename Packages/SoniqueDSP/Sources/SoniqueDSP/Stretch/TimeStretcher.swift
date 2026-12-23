import Foundation
import os

/// High-quality streaming time-stretch and pitch-shift.
///
/// * `music` — phase-locked phase vocoder with transient preservation and multichannel
///   phase coherence (see `PhaseVocoderEngine`).
/// * `speech` — WSOLA: lower latency and very clean on voice.
///
/// Pitch shifting stretches by `pitchRatio` and then resamples by `1 / pitchRatio` with the
/// high-quality `SincResampler`, so duration is preserved. Output is aligned with the input
/// (frame 0 maps to frame 0) and, after `finish`, its length is exactly
/// `round(Σ inputFrames × timeRatio)` — i.e. `round(input × timeRatio)` for a constant ratio.
///
/// Not thread-safe; offline use only (it allocates).
public final class TimeStretcher {
    public enum Mode: String, Sendable, CaseIterable { case music, speech }

    public let channelCount: Int
    public let sampleRate: Double
    public let mode: Mode

    /// Output duration ÷ input duration (2 = twice as long). Settable before the first
    /// `process`; later changes apply to subsequent input (used for gliding ratios).
    public var timeRatio: Double {
        didSet { timeRatio = Self.clampRatio(timeRatio) }
    }

    /// Frequency multiplier (2 = up an octave). Same update rules as `timeRatio`.
    public var pitchRatio: Double {
        didSet { pitchRatio = Self.clampRatio(pitchRatio) }
    }

    /// Lowest `1 / pitchRatio` that will ever be used (sets the resampler's anti-alias
    /// cutoff when the pitch ratio glides). Nil = derived from the ratio at the first process.
    var minimumResampleRatio: Double?
    /// When false the identity (1×, 1×) case still runs through the engine, so ratios may
    /// change later without a latency jump.
    var allowsIdentityBypass = true

    private var engine: (any StretchEngine)?
    private var resamplers: [SincResampler] = []
    private var bypass = false
    private var started = false
    private var queue: [[Float]]
    private var queueHead = 0
    private var engineOut: [[Float]]
    private var emitted = 0
    private var expectedBase = 0.0
    private var segmentFrames = 0
    private var segmentRatio = 1.0
    private static let log = Logger(subsystem: "com.macloving.sonique", category: "TimeStretcher")
    private static let signposter = OSSignposter(logger: log)

    /// Creates a stretcher for planar audio with `channelCount` channels (ratios start at 1).
    public init(channelCount: Int, sampleRate: Double, mode: Mode) {
        self.channelCount = max(channelCount, 1)
        self.sampleRate = sampleRate
        self.mode = mode
        timeRatio = 1
        pitchRatio = 1
        queue = Array(repeating: [], count: max(channelCount, 1))
        engineOut = queue
    }

    private static func clampRatio(_ r: Double) -> Double {
        guard r.isFinite, r > 0 else { return 1 }
        return min(max(r, 1.0 / 64), 64)
    }

    /// Input latency of the engine (frames of look-ahead it needs before emitting output).
    public var latencyFrames: Int {
        switch mode {
        case .music: RealFFT.nextPowerOfTwo(max(Int(sampleRate / 12), 512)) / 2
        case .speech: Int((sampleRate * 0.042).rounded())
        }
    }

    /// Feeds the next input chunk and appends every output frame that is already final.
    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) {
        if !started { start() }
        noteRatioSegment()
        segmentFrames += chunk.frameCount
        if bypass {
            output.append(chunk)
            emitted += chunk.frameCount
            return
        }
        guard let engine else { return }
        engine.ratio = timeRatio * pitchRatio
        engine.push(chunk.channels, count: chunk.frameCount)
        engine.run(into: &engineOut)
        drainEngine(final: false)
        emit(limit: Int(expectedLength.rounded(.down)), into: &output)
    }

    /// Flushes the engine and resampler; afterwards the total output length is exact.
    public func finish(into output: inout AudioOutput) {
        if !started { start() }
        let target = Int(expectedLength.rounded())
        if !bypass, let engine {
            engine.finish(into: &engineOut)
            drainEngine(final: true)
            emit(limit: target, into: &output)
        }
        // Pad (never more than a few frames in practice) so the length is exact.
        let missing = target - emitted
        if missing > 0 {
            for c in 0..<output.channelCount { output.append(channel: c, [Float](repeating: 0, count: missing)) }
            emitted = target
        }
    }

    /// Convenience: whole-buffer render; output length == round(input × timeRatio).
    public static func render(_ input: [[Float]], sampleRate: Double, timeRatio: Double, pitchRatio: Double, mode: Mode) -> [[Float]] {
        let channels = max(input.count, 1)
        let stretcher = TimeStretcher(channelCount: channels, sampleRate: sampleRate, mode: mode)
        stretcher.timeRatio = timeRatio
        stretcher.pitchRatio = pitchRatio
        let frames = input.map(\.count).min() ?? 0
        var out = AudioOutput(channelCount: channels, reservingCapacity: Int(Double(frames) * stretcher.timeRatio) + 16)
        let state = signposter.beginInterval("render", "\(frames) frames")
        defer { signposter.endInterval("render", state) }
        var pos = 0
        let block = 65_536
        withExtendedLifetime(input) {
            while pos < frames {
                let n = min(block, frames - pos)
                let ptrs: [UnsafeBufferPointer<Float>] = (0..<channels).map { c in
                    input[min(c, input.count - 1)].withUnsafeBufferPointer { UnsafeBufferPointer(start: $0.base + pos, count: n) }
                }
                stretcher.process(AudioChunk(channels: ptrs, frameCount: n, startFrame: Int64(pos)), into: &out)
                pos += n
            }
        }
        stretcher.finish(into: &out)
        return out.channels.map { Array($0.prefix(Int((Double(frames) * stretcher.timeRatio).rounded()))) }
    }

    // MARK: - Internals

    private var expectedLength: Double { expectedBase + Double(segmentFrames) * segmentRatio }

    private func noteRatioSegment() {
        guard timeRatio != segmentRatio else { return }
        expectedBase += Double(segmentFrames) * segmentRatio
        segmentFrames = 0
        segmentRatio = timeRatio
    }

    private func start() {
        started = true
        segmentRatio = timeRatio
        if allowsIdentityBypass && timeRatio == 1 && pitchRatio == 1 {
            bypass = true
            return
        }
        let r = timeRatio * pitchRatio
        switch mode {
        case .music: engine = PhaseVocoderEngine(channelCount: channelCount, sampleRate: sampleRate, ratio: r)
        case .speech: engine = WSOLAEngine(channelCount: channelCount, sampleRate: sampleRate, ratio: r)
        }
        if pitchRatio != 1 || minimumResampleRatio != nil {
            let minimum = min(minimumResampleRatio ?? 1 / pitchRatio, 1 / pitchRatio)
            resamplers = (0..<channelCount).map { _ in SincResampler(ratio: 1 / pitchRatio, quality: .high, minimumRatio: minimum) }
        }
    }

    /// Moves engine output through the resamplers (if any) into the emit queue.
    private func drainEngine(final: Bool) {
        if resamplers.isEmpty {
            for c in 0..<channelCount {
                queue[c].append(contentsOf: engineOut[c])
                engineOut[c].removeAll(keepingCapacity: true)
            }
            return
        }
        for c in 0..<channelCount {
            resamplers[c].ratio = 1 / pitchRatio
            engineOut[c].withUnsafeBufferPointer { resamplers[c].process($0, output: &queue[c]) }
            if final { resamplers[c].flush(output: &queue[c]) }
            engineOut[c].removeAll(keepingCapacity: true)
        }
    }

    private func emit(limit: Int, into output: inout AudioOutput) {
        let available = (queue.map(\.count).min() ?? 0) - queueHead
        let n = min(available, limit - emitted)
        if n > 0 {
            for c in 0..<channelCount {
                queue[c].withUnsafeBufferPointer { output.append(channel: c, UnsafeBufferPointer(rebasing: $0[queueHead..<(queueHead + n)])) }
            }
            queueHead += n
            emitted += n
        }
        if queueHead > 262_144 {
            for c in 0..<channelCount { queue[c].removeFirst(min(queueHead, queue[c].count)) }
            queueHead = 0
        }
    }
}
