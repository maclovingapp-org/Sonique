import Foundation

/// Compressor (Audacity 3.6+ design): soft-knee gain computer in dB, attack/release
/// smoothing of the gain reduction, look-ahead delay, peak or RMS detection and make-up
/// gain. Channels are linked (one gain for all channels).
///
/// Latency equals the look-ahead; hosts re-query `latencyFrames` after `setParameters`.
public final class CompressorProcessor: RealtimeProcessor, @unchecked Sendable {
    private enum P: Int { case threshold, makeup, knee, ratio, lookahead, attack, release, detection }

    static let specs: [ParamSpec] = [
        ParamSpec("threshold", "Threshold", .number(min: -60, max: 0, default: -10, unit: .decibels)),
        ParamSpec("makeupGain", "Make-up gain", .number(min: -30, max: 30, default: 0, unit: .decibels)),
        ParamSpec("kneeWidth", "Knee width", .number(min: 0, max: 30, default: 5, unit: .decibels)),
        ParamSpec("ratio", "Ratio", .number(min: 1, max: 100, default: 10, unit: .ratio, scale: .logarithmic)),
        ParamSpec("lookahead", "Lookahead", .number(min: 0, max: 1000, default: 1, unit: .milliseconds)),
        ParamSpec("attack", "Attack", .number(min: 0, max: 1000, default: 30, unit: .milliseconds)),
        ParamSpec("release", "Release", .number(min: 0, max: 1000, default: 150, unit: .milliseconds)),
        ParamSpec("detection", "Compress based on", .choice(options: ["Peak", "RMS"], default: 0),
                  help: "Peak reacts to every transient; RMS follows perceived level (10 ms window)."),
    ]

    private let bank = AtomicParameterBank(count: CompressorProcessor.specs.count)
    private var sampleRate = 48_000.0
    private var channelCapacity = 0
    private var ringSize = 1
    private var ring: UnsafeMutablePointer<Float>?
    private var writePos = 0
    private var reductionDB = 0.0
    private var meanSquare = 0.0

    public init(parameters: EffectParameters) {
        DynamicsKit.store(parameters, specs: CompressorProcessor.specs, into: bank)
    }

    deinit { ring?.deallocate() }

    private func value(_ p: P) -> Double { bank.load(p.rawValue) }

    public var latencyFrames: Int { Int((value(.lookahead) / 1000 * sampleRate).rounded()) }

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        self.sampleRate = sampleRate
        ring?.deallocate()
        channelCapacity = max(channelCount, 1)
        ringSize = RealFFT.nextPowerOfTwo(Int(sampleRate) + 2)
        ring = DynamicsKit.allocateZeroed(Float.self, channelCapacity * ringSize)
        reset()
    }

    public func setParameters(_ parameters: EffectParameters) {
        DynamicsKit.store(parameters, specs: CompressorProcessor.specs, into: bank)
    }

    public func reset() {
        ring?.update(repeating: 0, count: channelCapacity * ringSize)
        writePos = 0
        reductionDB = 0
        meanSquare = 0
    }

    /// The static curve for a parameter set (used by `process` and the effect sheet).
    public static func gainComputer(_ p: EffectParameters) -> DynamicsKit.GainComputer {
        let n = p.normalized(for: specs)
        return DynamicsKit.GainComputer(thresholdDB: n.number("threshold"), ratio: n.number("ratio"), kneeDB: n.number("kneeWidth"))
    }

    public func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        guard let ring else { return }
        let chans = min(channelCount, channelCapacity)
        guard chans > 0 else { return }
        let gc = DynamicsKit.GainComputer(thresholdDB: value(.threshold), ratio: value(.ratio), kneeDB: value(.knee))
        let makeup = value(.makeup)
        let delay = min(latencyFrames, ringSize - 1)
        let attack = DynamicsKit.onePole(seconds: value(.attack) / 1000, sampleRate: sampleRate)
        let release = DynamicsKit.onePole(seconds: value(.release) / 1000, sampleRate: sampleRate)
        let rms = value(.detection) >= 0.5
        let rmsCoeff = DynamicsKit.onePole(seconds: 0.01, sampleRate: sampleRate)
        let invChans = 1 / Double(chans)
        let mask = ringSize - 1
        for i in 0..<frameCount {
            var level = 0.0
            if rms {
                var sq = 0.0
                for c in 0..<chans {
                    let x = Double(channels[c][i])
                    sq += x * x
                }
                meanSquare = sq * invChans + rmsCoeff * (meanSquare - sq * invChans)
                level = meanSquare.squareRoot()
            } else {
                for c in 0..<chans { level = max(level, Double(abs(channels[c][i]))) }
            }
            let target = gc.gainDB(20 * log10(max(level, 1e-10)))
            let coeff = target < reductionDB ? attack : release
            reductionDB = target + coeff * (reductionDB - target)
            let gain = Float(pow(10, (reductionDB + makeup) / 20))
            let readPos = (writePos - delay) & mask
            for c in 0..<chans {
                let base = ring + c * ringSize
                base[writePos] = channels[c][i]
                channels[c][i] = base[readPos] * gain
            }
            writePos = (writePos + 1) & mask
        }
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.compressor",
        name: "Compressor",
        category: .volumeCompression,
        summary: "Reduces the dynamic range: loud parts are turned down above the threshold.",
        params: specs,
        factoryPresets: [
            EffectPreset("Gentle Leveling", numbers: ["threshold": -18, "makeupGain": 3, "kneeWidth": 10, "ratio": 2, "lookahead": 1, "attack": 30, "release": 300, "detection": 1]),
            EffectPreset("Vocal", numbers: ["threshold": -20, "makeupGain": 6, "kneeWidth": 6, "ratio": 4, "lookahead": 1, "attack": 10, "release": 120, "detection": 0]),
            EffectPreset("Podcast", numbers: ["threshold": -24, "makeupGain": 8, "kneeWidth": 8, "ratio": 3, "lookahead": 5, "attack": 5, "release": 200, "detection": 1]),
            EffectPreset("Drum Bus Punch", numbers: ["threshold": -15, "makeupGain": 4, "kneeWidth": 3, "ratio": 4, "lookahead": 0, "attack": 30, "release": 80, "detection": 0]),
            EffectPreset("Heavy", numbers: ["threshold": -30, "makeupGain": 12, "kneeWidth": 5, "ratio": 10, "lookahead": 2, "attack": 2, "release": 100, "detection": 0]),
        ],
        realtime: { CompressorProcessor(parameters: $0) },
        response: { p, _ in
            let gc = gainComputer(p)
            let makeup = p.normalized(for: specs).number("makeupGain")
            return DynamicsKit.transferCurve(range: -60...0, outputRange: -60...max(12, makeup)) { gc.outputDB($0) + makeup }
        },
        offline: { DynamicsKit.RealtimeRenderer(CompressorProcessor(parameters: $0)) }
    )
}

/// Limiter (Audacity 3.6+): brick-wall look-ahead limiter with hard or soft knee,
/// optional true-peak (4× oversampled) detection and make-up to a target level.
public final class LimiterProcessor: RealtimeProcessor, @unchecked Sendable {
    private enum P: Int { case threshold, makeupTarget, knee, kneeWidth, lookahead, release, truePeak }

    static let maximumLookaheadMs = 50.0

    static let specs: [ParamSpec] = [
        ParamSpec("threshold", "Threshold", .number(min: -30, max: 0, default: -5, unit: .decibels),
                  help: "Peaks are held at this level before make-up (acts as input gain)."),
        ParamSpec("makeupTarget", "Make-up target", .number(min: -30, max: 0, default: -1, unit: .decibels),
                  help: "Output ceiling: limited peaks are raised to this level."),
        ParamSpec("knee", "Knee", .choice(options: ["Hard", "Soft"], default: 1)),
        ParamSpec("kneeWidth", "Knee width", .number(min: 0.1, max: 10, default: 2, unit: .decibels), advanced: true),
        ParamSpec("lookahead", "Lookahead", .number(min: 0, max: maximumLookaheadMs, default: 1, unit: .milliseconds)),
        ParamSpec("release", "Release", .number(min: 1, max: 1000, default: 20, unit: .milliseconds)),
        ParamSpec("truePeak", "True peak", .toggle(default: false),
                  help: "Detects inter-sample peaks with 4× oversampling (adds 6 samples of latency)."),
    ]

    private let bank = AtomicParameterBank(count: LimiterProcessor.specs.count)
    private var sampleRate = 48_000.0
    /// Owns the core; the audio thread reads it through the unowned(unsafe) alias so no
    /// reference counting happens in `process`.
    private var coreStorage: DynamicsKit.LimiterCore
    private unowned(unsafe) var core: DynamicsKit.LimiterCore

    public init(parameters: EffectParameters) {
        DynamicsKit.store(parameters, specs: LimiterProcessor.specs, into: bank)
        coreStorage = DynamicsKit.LimiterCore(maxChannels: 1, maxWindow: 1)
        core = coreStorage
    }

    private func value(_ p: P) -> Double { bank.load(p.rawValue) }

    private var window: Int { Int((value(.lookahead) / 1000 * sampleRate).rounded()) + 1 }

    public var latencyFrames: Int { DynamicsKit.LimiterCore.latency(window: window, truePeak: value(.truePeak) >= 0.5) }

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        self.sampleRate = sampleRate
        let maxWindow = Int(LimiterProcessor.maximumLookaheadMs / 1000 * sampleRate) + 2
        let c = DynamicsKit.LimiterCore(maxChannels: max(channelCount, 1), maxWindow: maxWindow)
        c.configure(window: window, truePeak: value(.truePeak) >= 0.5)
        coreStorage = c
        core = c
    }

    public func setParameters(_ parameters: EffectParameters) {
        DynamicsKit.store(parameters, specs: LimiterProcessor.specs, into: bank)
    }

    public func reset() { core.reset() }

    /// The static curve (before make-up) for a parameter set.
    public static func curve(_ p: EffectParameters) -> DynamicsKit.LimiterCurve {
        let n = p.normalized(for: specs)
        return DynamicsKit.LimiterCurve(ceilingDB: n.number("threshold"), kneeDB: n.int("knee") == 1 ? n.number("kneeWidth") : 0)
    }

    public func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        core.configure(window: window, truePeak: value(.truePeak) >= 0.5)
        let curve = DynamicsKit.LimiterCurve(ceilingDB: value(.threshold), kneeDB: value(.knee) >= 0.5 ? value(.kneeWidth) : 0)
        let kneeStart = Decibels.toLinear(curve.ceilingDB - curve.kneeDB)
        let makeup = Float(Decibels.toLinear(value(.makeupTarget) - value(.threshold)))
        let release = DynamicsKit.onePole(seconds: value(.release) / 1000, sampleRate: sampleRate)
        core.process(channels, channelCount: channelCount, frameCount: frameCount, release: release, makeup: makeup) { level in
            guard level > kneeStart else { return 1 }
            let out = pow(10, curve.outputDB(20 * log10(level)) / 20)
            return min(1, out / level * (1 - 1e-6))
        }
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.limiter",
        name: "Limiter",
        category: .volumeCompression,
        summary: "Stops peaks from exceeding a ceiling, with look-ahead so nothing slips through.",
        params: specs,
        factoryPresets: [
            EffectPreset("Mastering (−1 dBTP)", numbers: ["threshold": -6, "makeupTarget": -1, "knee": 1, "kneeWidth": 2, "lookahead": 5, "release": 50, "truePeak": 1]),
            EffectPreset("Podcast (−1.5 dB)", numbers: ["threshold": -8, "makeupTarget": -1.5, "knee": 1, "kneeWidth": 3, "lookahead": 3, "release": 100, "truePeak": 1]),
            EffectPreset("Safety Clip Guard", numbers: ["threshold": -0.3, "makeupTarget": -0.3, "knee": 0, "lookahead": 1, "release": 20, "truePeak": 0]),
            EffectPreset("Loud", numbers: ["threshold": -12, "makeupTarget": -0.5, "knee": 1, "kneeWidth": 4, "lookahead": 2, "release": 30, "truePeak": 1]),
        ],
        realtime: { LimiterProcessor(parameters: $0) },
        response: { p, _ in
            let c = curve(p)
            let n = p.normalized(for: specs)
            let makeup = n.number("makeupTarget") - n.number("threshold")
            return DynamicsKit.transferCurve(range: -60...0, outputRange: -60...6) { c.outputDB($0) + makeup }
        },
        offline: { DynamicsKit.RealtimeRenderer(LimiterProcessor(parameters: $0)) }
    )
}
