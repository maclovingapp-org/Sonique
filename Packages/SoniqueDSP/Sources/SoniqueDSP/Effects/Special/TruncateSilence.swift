import Foundation

/// Truncate Silence (Audacity semantics): runs where every channel stays below the threshold
/// for at least `minimum` seconds are shortened — to `truncateTo` seconds, or (compress mode)
/// to `minimum + (length − minimum) × compress %` — by cutting out their middle and
/// crossfading the join over 100 frames.
///
/// All channels handed to one instance are treated as one track (silence must be common).
/// "Truncate tracks independently" is honoured by the host: independent → one instance per
/// track; otherwise all selected tracks' channels go through one instance.
public final class TruncateSilence: OfflineProcessor {
    public enum Action: Int, Sendable { case truncate, compress }
    static let blendFrames = 100

    private let threshold: Float
    private let action: Action
    private let minimum: Double
    private let truncateTo: Double
    private let compressPercent: Double
    private var minimumFrames = 1
    private var sampleRate = 48_000.0
    private var channelCount = 1
    /// The current (still growing) run of silent frames.
    private var run: [[Float]] = []
    private var removed = 0

    public init(_ p: EffectParameters) {
        threshold = Float(Decibels.toLinear(p.number("threshold", -20)))
        action = Action(rawValue: p.int("action")) ?? .truncate
        minimum = max(p.number("minimum", 0.5), 0.001)
        truncateTo = max(p.number("truncateTo", 0.5), 0)
        compressPercent = min(max(p.number("compress", 50), 0), 100)
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        sampleRate = format.sampleRate
        channelCount = max(format.channelCount, 1)
        minimumFrames = max(Int((minimum * sampleRate).rounded()), 1)
        run = Array(repeating: [], count: channelCount)
        removed = 0
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        let n = chunk.frameCount
        var i = 0
        while i < n {
            // Extent of the next loud (or silent) stretch.
            let silent = isSilent(chunk, i)
            var j = i + 1
            while j < n && isSilent(chunk, j) == silent { j += 1 }
            if silent {
                for c in 0..<channelCount { run[c].append(contentsOf: chunk.channels[min(c, chunk.channels.count - 1)][i..<j]) }
            } else {
                flushRun(into: &output)
                for c in 0..<channelCount {
                    output.append(channel: c, UnsafeBufferPointer(rebasing: chunk.channels[min(c, chunk.channels.count - 1)][i..<j]))
                }
            }
            i = j
        }
    }

    public func finish(into output: inout AudioOutput) throws {
        flushRun(into: &output)
    }

    public func report() -> AnalysisReport? {
        AnalysisReport(title: "Truncate Silence", lines: [.init("Removed", String(format: "%.3f s", Double(removed) / sampleRate))])
    }

    @inline(__always)
    private func isSilent(_ chunk: AudioChunk, _ i: Int) -> Bool {
        for ch in chunk.channels where abs(ch[i]) >= threshold { return false }
        return true
    }

    /// Output length of a silent run of `length` frames.
    func outputLength(forRun length: Int) -> Int {
        guard length >= minimumFrames else { return length }
        let out: Double
        switch action {
        case .truncate: out = min(truncateTo * sampleRate, Double(length))
        case .compress: out = Double(minimumFrames) + Double(length - minimumFrames) * compressPercent / 100
        }
        return min(max(Int(out.rounded()), 0), length)
    }

    private func flushRun(into output: inout AudioOutput) {
        let length = run.first?.count ?? 0
        guard length > 0 else { return }
        let keep = outputLength(forRun: length)
        for c in 0..<channelCount {
            if keep == length {
                output.append(channel: c, run[c])
                continue
            }
            let head = keep / 2
            let tail = keep - head
            var out = Array(run[c][0..<head])
            out.append(contentsOf: run[c][(length - tail)..<length])
            // Crossfade across the cut using the audio just before the kept tail.
            let blend = min(Self.blendFrames, head, length - tail - head)
            for k in 0..<blend {
                let a = Float(k + 1) / Float(blend + 1)
                let joinIndex = head - blend + k
                out[joinIndex] = run[c][joinIndex] * (1 - a) + run[c][length - tail - blend + k] * a
            }
            output.append(channel: c, out)
        }
        removed += length - keep
        for c in 0..<channelCount { run[c].removeAll(keepingCapacity: true) }
    }
}

/// Stereo Widener (Sonique extra): mid/side width, mid/side balance, and mono-below-frequency
/// for tight bass (the side signal is high-passed with a 12 dB/oct Butterworth).
public final class StereoWidener: RealtimeProcessor, @unchecked Sendable {
    enum P: Int { case width, balance, bassMono }

    static let params: [ParamSpec] = [
        ParamSpec("width", "Width", .number(min: 0, max: 200, default: 150, unit: .percent), help: "0 = mono, 100 = unchanged, 200 = twice as wide."),
        ParamSpec("balance", "Mid/Side balance", .number(min: -100, max: 100, default: 0, unit: .percent),
                  help: "Negative favours the centre (mid), positive the sides."),
        ParamSpec("bassMono", "Bass mono below", .number(min: 0, max: 500, default: 120, unit: .hertz), help: "0 = off."),
    ]

    private let parameters = CreativeKit.RealtimeParameters(specs: StereoWidener.params)
    private var sampleRate = 48_000.0
    private var sideFilter = BiquadState()
    private var coefficients = BiquadCoefficients.identity
    private var seenGeneration = -1

    public init(_ parameters: EffectParameters) { self.parameters.store(parameters) }

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        self.sampleRate = sampleRate
        seenGeneration = -1
        sideFilter.reset()
    }

    public func setParameters(_ parameters: EffectParameters) { self.parameters.store(parameters) }

    public func reset() { sideFilter.reset() }

    public func process(_ io: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        guard channelCount >= 2 else { return }
        let g = parameters.generation
        let cutoff = parameters.value(P.bassMono.rawValue)
        if g != seenGeneration {
            seenGeneration = g
            coefficients = cutoff > 0 ? .design(.highPass, frequency: cutoff, sampleRate: sampleRate) : .identity
        }
        let width = parameters.value(P.width.rawValue) / 100
        let balance = parameters.value(P.balance.rawValue) / 100
        let midGain = min(1, 1 - balance), sideGain = min(1, 1 + balance) * width
        let l = io[0], r = io[1]
        let c = coefficients
        var state = sideFilter
        for i in 0..<frameCount {
            let mid = 0.5 * (Double(l[i]) + Double(r[i]))
            var side = 0.5 * (Double(l[i]) - Double(r[i]))
            if cutoff > 0 { side = state.tick(side, c) }
            let m = mid * midGain, s = side * sideGain
            l[i] = Float(m + s)
            r[i] = Float(m - s)
        }
        sideFilter = state
    }
}
