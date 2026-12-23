import Foundation

/// Echo (Audacity semantics): `y[n] = x[n] + decay · y[n − delay]` — a feedback comb, so the
/// impulse response has taps at `k · delay` with amplitude `decayᵏ`. Length is unchanged.
public final class Echo: RealtimeProcessor, @unchecked Sendable {
    static let params: [ParamSpec] = [
        ParamSpec("delay", "Delay time", .number(min: 0.001, max: maximumDelay, default: 1, unit: .seconds, scale: .logarithmic)),
        ParamSpec("decay", "Decay factor", .number(min: 0, max: 1, default: 0.5, unit: .factor, step: 0.01)),
    ]
    /// Longest delay the real-time buffers are sized for.
    static let maximumDelay = 10.0

    private let parameters = CreativeKit.RealtimeParameters(specs: Echo.params)
    private var lines: UnsafeMutablePointer<CreativeKit.RTDelay>?
    private var lineCount = 0
    private var sampleRate = 48_000.0

    public init(_ parameters: EffectParameters) {
        self.parameters.store(parameters)
    }

    deinit { releaseLines() }

    private func releaseLines() {
        guard let lines else { return }
        for i in 0..<lineCount { lines[i].free() }
        lines.deinitialize(count: lineCount)
        lines.deallocate()
        self.lines = nil
    }

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        releaseLines()
        self.sampleRate = sampleRate
        lineCount = max(channelCount, 1)
        let l = UnsafeMutablePointer<CreativeKit.RTDelay>.allocate(capacity: lineCount)
        for i in 0..<lineCount { (l + i).initialize(to: CreativeKit.RTDelay(maximumDelay: Int(Echo.maximumDelay * sampleRate) + 1)) }
        lines = l
    }

    public func setParameters(_ parameters: EffectParameters) { self.parameters.store(parameters) }

    public func reset() {
        guard let lines else { return }
        for i in 0..<lineCount { lines[i].clear() }
    }

    public var tailFrames: Int {
        let decay = parameters.value(1)
        guard decay > 0 else { return 0 }
        // Echoes until they fall below −60 dB.
        let repeats = decay < 1 ? min(ceil(-3 / log10(decay)), 1000) : 1000
        return min(Int(repeats * parameters.value(0) * sampleRate), Int(60 * sampleRate))
    }

    public func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        guard let lines else { return }
        let delay = max(Int((parameters.value(0) * sampleRate).rounded()), 1)
        let decay = Float(parameters.value(1))
        for c in 0..<min(channelCount, lineCount) {
            let buf = channels[c]
            for i in 0..<frameCount {
                let y = buf[i] + decay * lines[c].read(integer: delay)
                lines[c].push(y)
                buf[i] = y
            }
        }
    }
}

/// Delay (Audacity's Nyquist "Delay"): a series of echoes, each quieter by `delayLevel` dB and
/// shifted by `pitchShift` semitones more than the previous one, spaced regularly or like a
/// bouncing ball (gaps shrinking) or a reverse bouncing ball (gaps growing).
///
/// The whole selection is buffered and rendered in `finish` (echoes are full copies of it).
public final class Delay: OfflineProcessor {
    public enum Kind: Int, Sendable { case regular, bouncingBall, reverseBouncingBall }
    public enum PitchMode: Int, Sendable { case pitchTempo, lowQualityShift, highQualityShift }

    private let kind: Kind
    private let levelDB: Double
    private let delayTime: Double
    private let pitchMode: PitchMode
    private let shift: Double
    private let echoes: Int
    private let allowDurationChange: Bool
    private var input: [[Float]] = []
    private var sampleRate = 48_000.0

    public init(_ p: EffectParameters) {
        kind = Kind(rawValue: p.int("delayType")) ?? .regular
        levelDB = p.number("delayLevel", -6)
        delayTime = max(p.number("delayTime", 0.3), 0)
        pitchMode = PitchMode(rawValue: p.int("pitchType")) ?? .pitchTempo
        shift = p.number("pitchShift")
        echoes = max(p.int("echoes", 5), 1)
        allowDurationChange = p.bool("allowDurationChange", true)
    }

    /// Onset time (seconds) of echo `n` (1-based), as in delay.ny.
    func echoTimes() -> [Double] {
        let step = kind == .regular ? delayTime : delayTime / Double(echoes)
        var t = 0.0
        return (1...echoes).map { n in
            switch kind {
            case .regular: t += step
            case .bouncingBall: t += step * Double(echoes + 1 - n)
            case .reverseBouncingBall: t += step * Double(n)
            }
            return t
        }
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        sampleRate = format.sampleRate
        input = Array(repeating: [], count: max(format.channelCount, 1))
        for c in input.indices { input[c].reserveCapacity(Int(format.totalFrames)) }
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        for c in input.indices { input[c].append(contentsOf: chunk.channels[min(c, chunk.channels.count - 1)]) }
    }

    public func finish(into output: inout AudioOutput) throws {
        let frames = input.first?.count ?? 0
        let times = echoTimes()
        // Render each echo for all channels at once (keeps stretched stereo coherent).
        var rendered: [(offset: Int, audio: [[Float]])] = []
        for (i, t) in times.enumerated() {
            let n = Double(i + 1)
            let gain = Float(Decibels.toLinear(n * levelDB))
            let ratio = Pitch.ratio(semitones: n * shift)
            var audio: [[Float]]
            if ratio == 1 {
                audio = input
            } else {
                switch pitchMode {
                case .pitchTempo:
                    audio = input.map { SincResampler.resample($0, ratio: 1 / ratio) }
                case .lowQualityShift:
                    audio = TimeStretcher.render(input, sampleRate: sampleRate, timeRatio: 1, pitchRatio: ratio, mode: .speech)
                case .highQualityShift:
                    audio = TimeStretcher.render(input, sampleRate: sampleRate, timeRatio: 1, pitchRatio: ratio, mode: .music)
                }
            }
            for c in audio.indices { VectorOps.scale(&audio[c], audio[c].count, by: gain) }
            rendered.append((Int((t * sampleRate).rounded()), audio))
        }
        var length = frames
        if allowDurationChange {
            for r in rendered { length = max(length, r.offset + (r.audio.first?.count ?? 0)) }
        }
        for c in input.indices {
            var out = input[c]
            out.append(contentsOf: repeatElement(0, count: length - frames))
            for r in rendered {
                let src = r.audio[c]
                let n = min(src.count, length - r.offset)
                guard n > 0 else { continue }
                out.withMutableBase { dst in src.withBase { VectorOps.mixAdd($0, into: dst + r.offset, n) } }
            }
            output.append(channel: c, out)
        }
        input = []
    }
}
