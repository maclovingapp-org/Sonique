import Foundation

/// Adjustable Fade (Audacity's `adjustable-fade.ny`): fade up/down or S-curve between two
/// levels given as % of the original or dB, with a mid-fade adjustment, or one of the
/// "Handy Presets" shapes.
public final class AdjustableFadeProcessor: DynamicsKit.EnvelopeProcessor {
    /// "Handy Presets (override controls)" in Audacity's order.
    public static let handyPresets = [
        "None Selected", "Linear In", "Linear Out", "Exponential In", "Exponential Out",
        "Logarithmic In", "Logarithmic Out", "Rounded In", "Rounded Out", "Cosine In",
        "Cosine Out", "S-Curve In", "S-Curve Out",
    ]

    static let specs: [ParamSpec] = [
        ParamSpec("type", "Fade Type", .choice(options: ["Fade Up", "Fade Down", "S-Curve Up", "S-Curve Down"], default: 0)),
        ParamSpec("curve", "Mid-fade Adjust", .number(min: -100, max: 100, default: 0, unit: .percent),
                  help: "Positive values keep the middle of the fade louder; negative values make it quieter."),
        ParamSpec("units", "Start/End as", .choice(options: ["% of Original", "dB Gain"], default: 0)),
        ParamSpec("gain0", "Start (or end)", .number(min: -1000, max: 1000, default: 0),
                  help: "Level at one end of the fade (% of the original, or dB)."),
        ParamSpec("gain1", "End (or start)", .number(min: -1000, max: 1000, default: 100),
                  help: "Level at the other end of the fade (% of the original, or dB)."),
        ParamSpec("preset", "Handy Presets (override controls)", .choice(options: handyPresets, default: 0)),
    ]

    private let p: EffectParameters

    public init(parameters: EffectParameters) {
        p = parameters.normalized(for: AdjustableFadeProcessor.specs)
    }

    override public func gain(at u: Double) -> Double { AdjustableFadeProcessor.gain(p, at: u) }

    /// Gain of the fade described by `parameters` at normalized position `u` (0…1).
    public static func gain(_ parameters: EffectParameters, at u: Double) -> Double {
        let u = min(max(u, 0), 1)
        switch parameters.int("preset") {
        case 1: return u
        case 2: return 1 - u
        case 3: return exponential(u)
        case 4: return exponential(1 - u)
        case 5: return logarithmic(u)
        case 6: return logarithmic(1 - u)
        case 7: return 1 - (1 - u) * (1 - u)
        case 8: return 1 - u * u
        case 9: return sin(Double.pi / 2 * u)
        case 10: return cos(Double.pi / 2 * u)
        case 11: return (1 - cos(Double.pi * u)) / 2
        case 12: return (1 + cos(Double.pi * u)) / 2
        default: return custom(parameters, u)
        }
    }

    /// 60 dB exponential ramp normalized to start at 0 and end at 1.
    static func exponential(_ u: Double) -> Double { (pow(1000, u) - 1) / 999 }

    /// The inverse of `exponential`: fast rise, slow finish.
    static func logarithmic(_ u: Double) -> Double { log10(1 + 999 * u) / 3 }

    private static func custom(_ p: EffectParameters, _ u: Double) -> Double {
        func level(_ g: Double) -> Double { p.int("units") == 1 ? Decibels.toLinear(g) : g / 100 }
        let a = level(p.number("gain0")), b = level(p.number("gain1", 100))
        let lo = min(a, b), hi = max(a, b)
        let c = p.number("curve") / 100
        let type = p.int("type")
        let t = type == 1 || type == 3 ? 1 - u : u        // position along the rising shape
        let shape: Double
        if type >= 2 {
            let w = pow(t, pow(2, -c))
            shape = (1 - cos(Double.pi * w)) / 2
        } else {
            shape = pow(t, pow(4, -c))
        }
        return lo + (hi - lo) * shape
    }

    static func preset(_ index: Int) -> EffectPreset {
        var params = EffectParameters.defaults(for: specs)
        params.set("preset", Double(index))
        return EffectPreset(handyPresets[index], params)
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.adjustableFade",
        name: "Adjustable Fade",
        category: .fading,
        summary: "Fades with a choice of shape, start and end levels, and mid-fade adjustment.",
        params: specs,
        factoryPresets: (1..<handyPresets.count).map { preset($0) },
        response: { p, _ in
            let n = p.normalized(for: specs)
            let values = (0...50).map { gain(n, at: Double($0) / 50) }
            let top = max(1, values.max() ?? 1)
            return DynamicsKit.shapeCurve(yRange: 0...top) { gain(n, at: $0) }
        },
        offline: { AdjustableFadeProcessor(parameters: $0) }
    )
}

extension DynamicsKit {
    /// Crossfade gain laws shared by Crossfade Tracks and the model-level "Crossfade Clips"
    /// operation. For every curve `gain(fadeIn: true, u)` rises 0 → 1 and
    /// `gain(fadeIn: false, u)` falls 1 → 0 as `u` goes 0 → 1.
    public enum CrossfadeCurve: String, Sendable, Codable, CaseIterable {
        /// Linear: the two gains always sum to 1 (best for correlated material).
        case constantGain
        /// Sine/cosine: the two powers always sum to 1 (best for uncorrelated material).
        case constantPower
        /// Raised cosine: gains sum to 1 with zero slope at both ends.
        case sCurve

        /// Gain at normalized position `position` (clamped to 0…1).
        public func gain(fadeIn: Bool, position: Double) -> Double {
            let u = min(max(position, 0), 1)
            let t = fadeIn ? u : 1 - u
            switch self {
            case .constantGain: return t
            case .constantPower: return sin(Double.pi / 2 * t)
            case .sCurve: return (1 - cos(Double.pi * t)) / 2
            }
        }
    }
}

/// Crossfade Tracks (Audacity's `crossfadetracks.ny`), applied to each selected track in
/// turn: fades the track in or out with a constant-gain or constant-power law. "Automatic"
/// fades out a track whose first half is louder than its second half, and in otherwise.
public final class CrossfadeProcessor: DynamicsKit.EnvelopeProcessor {
    static let specs: [ParamSpec] = [
        ParamSpec("type", "Fade type", .choice(options: ["Constant Gain", "Constant Power 1", "Constant Power 2", "Custom Curve"], default: 0)),
        ParamSpec("curve", "Custom curve", .number(min: 0, max: 1, default: 0),
                  help: "0 = constant gain, 1 = constant power (Custom Curve only)."),
        ParamSpec("direction", "Fade direction", .choice(options: ["Automatic", "Fade In", "Fade Out"], default: 0)),
    ]

    private let p: EffectParameters
    private var firstHalf = 0.0, secondHalf = 0.0
    private var fadeIn = true
    private var decided = false

    public init(parameters: EffectParameters) {
        p = parameters.normalized(for: CrossfadeProcessor.specs)
    }

    /// Whether the last run faded in (resolved after the analysis pass).
    public var isFadeIn: Bool { fadeIn }

    override public var needsAnalysisPass: Bool { p.int("direction") == 0 }

    override public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        try super.prepare(format: format, context: context)
        firstHalf = 0
        secondHalf = 0
        decided = !needsAnalysisPass
        fadeIn = p.int("direction") != 2
    }

    override public func analyze(_ chunk: AudioChunk) throws {
        let half = totalFrames / 2
        for i in 0..<chunk.frameCount {
            var e = 0.0
            for ch in chunk.channels { e += Double(ch[i] * ch[i]) }
            if chunk.startFrame + Int64(i) < half { firstHalf += e } else { secondHalf += e }
        }
    }

    override public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        if !decided {
            decided = true
            fadeIn = firstHalf <= secondHalf
        }
        try super.process(chunk, into: &output)
    }

    override public func gain(at u: Double) -> Double { CrossfadeProcessor.gain(p, fadeIn: fadeIn, at: u) }

    static func gain(_ p: EffectParameters, fadeIn: Bool, at u: Double) -> Double {
        let t = fadeIn ? u : 1 - u
        switch p.int("type") {
        case 1: return DynamicsKit.CrossfadeCurve.constantPower.gain(fadeIn: true, position: t)
        case 2: return min(max(t, 0), 1).squareRoot()
        case 3:
            let k = p.number("curve")
            return (1 - k) * t + k * sin(Double.pi / 2 * t)
        default: return DynamicsKit.CrossfadeCurve.constantGain.gain(fadeIn: true, position: t)
        }
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.crossfadeTracks",
        name: "Crossfade Tracks",
        category: .fading,
        summary: "Fades one track out while another fades in, with constant gain or constant power.",
        params: specs,
        factoryPresets: [
            EffectPreset("Constant Gain (Automatic)", numbers: ["type": 0, "direction": 0]),
            EffectPreset("Constant Power (Automatic)", numbers: ["type": 1, "direction": 0]),
            EffectPreset("Constant Power 2 (Automatic)", numbers: ["type": 2, "direction": 0]),
        ],
        response: { p, _ in
            let n = p.normalized(for: specs)
            return DynamicsKit.shapeCurve { gain(n, fadeIn: n.int("direction") != 2, at: $0) }
        },
        offline: { CrossfadeProcessor(parameters: $0) }
    )
}
