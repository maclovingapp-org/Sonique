import Foundation

/// Legacy Compressor (Audacity 2.x `Compressor.cpp`): Roger Dannenberg's "follow" envelope
/// (peak/RMS detector with decay, then a backwards attack pass so the envelope rises ahead of
/// transients), gain `(threshold / env)^(1 − 1/ratio)`, noise-floor gate on gain increases,
/// and an optional second pass that normalizes the result to 0 dB.
public final class LegacyCompressorProcessor: OfflineProcessor {
    static let blockSize = 65_536

    static let specs: [ParamSpec] = [
        ParamSpec("threshold", "Threshold", .number(min: -60, max: -1, default: -12, unit: .decibels)),
        ParamSpec("noiseFloor", "Noise Floor", .number(min: -80, max: -20, default: -40, unit: .decibels)),
        ParamSpec("ratio", "Ratio", .number(min: 1.1, max: 10, default: 2, unit: .ratio)),
        ParamSpec("attack", "Attack Time", .number(min: 0.1, max: 5, default: 0.2, unit: .seconds)),
        ParamSpec("release", "Release Time", .number(min: 1, max: 30, default: 1, unit: .seconds)),
        ParamSpec("normalize", "Make-up gain for 0 dB after compressing", .toggle(default: true)),
        ParamSpec("usePeak", "Compress based on Peaks", .toggle(default: false)),
    ]

    private let p: EffectParameters
    private var sampleRate = 48_000.0
    private var engines: [Engine] = []
    private var maximum: Float = 0
    private var normalizeScale: Float = 1
    private var analyzing = false

    public init(parameters: EffectParameters) {
        p = parameters.normalized(for: LegacyCompressorProcessor.specs)
    }

    public var needsAnalysisPass: Bool { p.bool("normalize") }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        sampleRate = format.sampleRate
        engines = (0..<max(format.channelCount, 1)).map { _ in Engine(p, sampleRate: format.sampleRate) }
        maximum = 0
        normalizeScale = 1
        analyzing = needsAnalysisPass
    }

    public func analyze(_ chunk: AudioChunk) throws {
        for (c, e) in engines.enumerated() where c < chunk.channels.count {
            e.push(chunk.channels[c].base, chunk.frameCount) { _ in }
        }
    }

    private func beginProcessingIfNeeded() {
        guard analyzing else { return }
        analyzing = false
        for e in engines { e.flush { _ in } }
        maximum = engines.map(\.maximum).max() ?? 0
        normalizeScale = maximum > 0 ? 1 / maximum : 1
        engines = engines.map { _ in Engine(p, sampleRate: sampleRate) }
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        beginProcessingIfNeeded()
        for (c, e) in engines.enumerated() where c < output.channelCount {
            let src = chunk.channels[min(c, chunk.channels.count - 1)]
            e.push(src.base, chunk.frameCount) { block in emit(block, channel: c, into: &output) }
        }
    }

    public func finish(into output: inout AudioOutput) throws {
        beginProcessingIfNeeded()
        for (c, e) in engines.enumerated() where c < output.channelCount {
            e.flush { block in emit(block, channel: c, into: &output) }
        }
    }

    private func emit(_ block: [Float], channel: Int, into output: inout AudioOutput) {
        if normalizeScale != 1 {
            var scaled = block
            scaled.withMutableBase { VectorOps.scale($0, block.count, by: normalizeScale) }
            output.append(channel: channel, scaled)
        } else {
            output.append(channel: channel, block)
        }
    }

    /// One channel of the two-buffer follow/compress pipeline.
    private final class Engine {
        let threshold: Double
        let noiseFloor: Double
        let attackFactor: Double
        let attackInverseFactor: Double
        let decayFactor: Double
        let compression: Double
        let usePeak: Bool
        private var circle = [Double](repeating: 0, count: 100)
        private var circlePos = 0
        private var rmsSum = 0.0
        private var noiseCounter = 100
        private var lastLevel: Double
        private var first = true
        private var block1: [Float]?
        private var follow1: [Double] = []
        private var block2: [Float] = []
        private(set) var maximum: Float = 0

        init(_ p: EffectParameters, sampleRate: Double) {
            threshold = Decibels.toLinear(p.number("threshold"))
            noiseFloor = Decibels.toLinear(p.number("noiseFloor"))
            attackInverseFactor = exp(log(threshold) / (sampleRate * p.number("attack") + 0.5))
            attackFactor = 1 / attackInverseFactor
            decayFactor = exp(log(threshold) / (sampleRate * p.number("release") + 0.5))
            let ratio = p.number("ratio")
            compression = ratio > 1 ? 1 - 1 / ratio : 0
            usePeak = p.bool("usePeak")
            lastLevel = threshold
            block2.reserveCapacity(LegacyCompressorProcessor.blockSize)
        }

        func push(_ src: UnsafePointer<Float>, _ n: Int, emit: ([Float]) -> Void) {
            var offset = 0
            while offset < n {
                let take = min(n - offset, LegacyCompressorProcessor.blockSize - block2.count)
                block2.append(contentsOf: UnsafeBufferPointer(start: src + offset, count: take))
                offset += take
                if block2.count == LegacyCompressorProcessor.blockSize { step(emit) }
            }
        }

        func flush(_ emit: ([Float]) -> Void) {
            if !block2.isEmpty { step(emit) }
            if let b1 = block1 {
                emit(compress(b1, follow1))
                block1 = nil
            }
        }

        private func step(_ emit: ([Float]) -> Void) {
            let current = block2
            block2 = []
            block2.reserveCapacity(LegacyCompressorProcessor.blockSize)
            if first {
                first = false
                lastLevel = threshold
                for x in current where Double(abs(x)) > lastLevel { lastLevel = Double(abs(x)) }
            }
            var env = [Double](repeating: 0, count: current.count)
            follow(current, &env)
            if let b1 = block1 { emit(compress(b1, follow1)) }
            block1 = current
            follow1 = env
        }

        private func averageCircle(_ value: Float) -> Double {
            rmsSum -= circle[circlePos]
            circle[circlePos] = Double(value) * Double(value)
            rmsSum += circle[circlePos]
            circlePos = (circlePos + 1) % circle.count
            return (max(rmsSum, 0) / Double(circle.count)).squareRoot()
        }

        /// Dannenberg's envelope follower (decay forward, attack backward, then propagate the
        /// rise into the previous block's envelope).
        private func follow(_ buffer: [Float], _ env: inout [Double]) {
            if !usePeak { rmsSum = circle.reduce(0, +) }
            var last = lastLevel
            for i in buffer.indices {
                let level = usePeak ? Double(abs(buffer[i])) : averageCircle(buffer[i])
                noiseCounter = level < noiseFloor ? noiseCounter + 1 : 0
                if noiseCounter < 100 {
                    last *= decayFactor
                    if last < threshold { last = threshold }
                    if level > last { last = level }
                }
                env[i] = last
            }
            lastLevel = last
            last = lastLevel
            for i in stride(from: env.count - 1, through: 0, by: -1) {
                last *= attackInverseFactor
                if last < threshold { last = threshold }
                if env[i] < last { env[i] = last } else { last = env[i] }
            }
            guard block1 != nil, !follow1.isEmpty else { return }
            for i in stride(from: follow1.count - 1, through: 0, by: -1) {
                last *= attackInverseFactor
                if last < threshold { last = threshold }
                if follow1[i] < last { follow1[i] = last } else { return }
            }
            // Could not back up far enough: project the starting level forward instead.
            last = follow1[0]
            for i in 1..<max(follow1.count, 1) {
                last *= attackFactor
                if follow1[i] > last { follow1[i] = last } else { return }
            }
            for i in env.indices {
                last *= attackFactor
                if env[i] > last { env[i] = last } else { return }
            }
            lastLevel = last
        }

        private func compress(_ buffer: [Float], _ env: [Double]) -> [Float] {
            var out = [Float](repeating: 0, count: buffer.count)
            let ref = usePeak ? 1.0 : threshold
            for i in buffer.indices {
                let y = Float(Double(buffer[i]) * pow(ref / env[i], compression))
                out[i] = y
                maximum = max(maximum, abs(y))
            }
            return out
        }
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.legacyCompressor",
        name: "Legacy Compressor",
        category: .volumeCompression,
        summary: "Audacity 2.x dynamic range compressor with noise floor and optional 0 dB make-up.",
        params: specs,
        factoryPresets: [
            EffectPreset("Default", numbers: ["threshold": -12, "noiseFloor": -40, "ratio": 2, "attack": 0.2, "release": 1, "normalize": 1, "usePeak": 0]),
            EffectPreset("Speech Leveler", numbers: ["threshold": -20, "noiseFloor": -45, "ratio": 3, "attack": 0.1, "release": 1.5, "normalize": 1, "usePeak": 0]),
            EffectPreset("Upward (Peaks)", numbers: ["threshold": -12, "noiseFloor": -40, "ratio": 2.5, "attack": 0.2, "release": 1, "normalize": 1, "usePeak": 1]),
        ],
        isLegacy: true,
        response: { p, _ in
            let n = p.normalized(for: specs)
            let t = n.number("threshold"), r = n.number("ratio")
            let c = 1 - 1 / r
            let usePeak = n.bool("usePeak")
            return DynamicsKit.transferCurve(range: -60...0) { x in
                usePeak ? x - c * max(x, t) : (x <= t ? x : x + c * (t - x))
            }
        },
        offline: { LegacyCompressorProcessor(parameters: $0) }
    )
}
