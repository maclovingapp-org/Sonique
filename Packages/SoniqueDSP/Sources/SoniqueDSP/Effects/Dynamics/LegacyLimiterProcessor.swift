import Foundation

/// Legacy Limiter (Audacity's Nyquist `limiter.ny`): Soft Limit, Hard Limit, Soft Clip or
/// Hard Clip at "Limit to (dB)", with separate left/right input gain, hold time and
/// optional make-up gain (so the limit level becomes 0 dB).
///
/// The limit types use the shared look-ahead core with the hold time as look-ahead (the
/// gain is held for that long, then released over four hold times); the clip types are
/// memoryless wave-shapers.
public final class LegacyLimiterProcessor: RealtimeProcessor, @unchecked Sendable {
    public enum LimitType: Int, Sendable, CaseIterable { case softLimit, hardLimit, softClip, hardClip }

    private enum P: Int { case type, gainLeft, gainRight, limit, hold, makeup }

    static let specs: [ParamSpec] = [
        ParamSpec("type", "Type", .choice(options: ["Soft Limit", "Hard Limit", "Soft Clip", "Hard Clip"], default: 0)),
        ParamSpec("gainLeft", "Input Gain (dB) mono/Left", .number(min: 0, max: 10, default: 0, unit: .decibels)),
        ParamSpec("gainRight", "Input Gain (dB) Right channel", .number(min: 0, max: 10, default: 0, unit: .decibels)),
        ParamSpec("limit", "Limit to (dB)", .number(min: -10, max: 0, default: -3, unit: .decibels)),
        ParamSpec("hold", "Hold (ms)", .number(min: 1, max: 50, default: 10, unit: .milliseconds)),
        ParamSpec("makeup", "Apply Make-up Gain", .choice(options: ["No", "Yes"], default: 0)),
    ]

    private let bank = AtomicParameterBank(count: LegacyLimiterProcessor.specs.count)
    private var sampleRate = 48_000.0
    private var coreStorage: DynamicsKit.LimiterCore
    private unowned(unsafe) var core: DynamicsKit.LimiterCore

    public init(parameters: EffectParameters) {
        DynamicsKit.store(parameters, specs: LegacyLimiterProcessor.specs, into: bank)
        coreStorage = DynamicsKit.LimiterCore(maxChannels: 1, maxWindow: 1)
        core = coreStorage
    }

    private func value(_ p: P) -> Double { bank.load(p.rawValue) }
    private var type: LimitType { LimitType(rawValue: Int(value(.type))) ?? .softLimit }
    private var window: Int { Int((value(.hold) / 1000 * sampleRate).rounded()) + 1 }

    public var latencyFrames: Int {
        switch type {
        case .softLimit, .hardLimit: DynamicsKit.LimiterCore.latency(window: window, truePeak: false)
        case .softClip, .hardClip: 0
        }
    }

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        self.sampleRate = sampleRate
        let c = DynamicsKit.LimiterCore(maxChannels: max(channelCount, 1), maxWindow: Int(0.05 * sampleRate) + 2)
        c.configure(window: window, truePeak: false)
        coreStorage = c
        core = c
    }

    public func setParameters(_ parameters: EffectParameters) {
        DynamicsKit.store(parameters, specs: LegacyLimiterProcessor.specs, into: bank)
    }

    public func reset() { core.reset() }

    /// Soft-clip wave-shaper: linear up to 1 − 1/π of the limit, then a tanh shoulder that
    /// approaches (never exceeds) the limit.
    @inline(__always)
    static func softClip(_ x: Float, limit: Float) -> Float {
        let knee = limit * (1 - 1 / Float.pi)
        let a = abs(x)
        guard a > knee else { return x }
        let span = limit - knee
        let y = knee + span * tanhf((a - knee) / span)
        return x < 0 ? -y : y
    }

    public func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        let limitDB = value(.limit)
        let limit = Float(Decibels.toLinear(limitDB))
        let makeup: Float = value(.makeup) >= 0.5 ? 1 / limit : 1
        for c in 0..<channelCount {
            let g = Float(Decibels.toLinear(c == 0 ? value(.gainLeft) : value(.gainRight)))
            if g != 1 { VectorOps.scale(channels[c], frameCount, by: g) }
        }
        switch type {
        case .hardClip:
            for c in 0..<channelCount {
                VectorOps.clip(channels[c], frameCount, limit: limit)
                if makeup != 1 { VectorOps.scale(channels[c], frameCount, by: makeup) }
            }
        case .softClip:
            for c in 0..<channelCount {
                let b = channels[c]
                for i in 0..<frameCount { b[i] = LegacyLimiterProcessor.softClip(b[i], limit: limit) * makeup }
            }
        case .softLimit, .hardLimit:
            core.configure(window: window, truePeak: false)
            let curve = DynamicsKit.LimiterCurve(ceilingDB: limitDB, kneeDB: type == .softLimit ? 6 : 0)
            let kneeStart = Decibels.toLinear(curve.ceilingDB - curve.kneeDB)
            let release = DynamicsKit.onePole(seconds: 4 * value(.hold) / 1000, sampleRate: sampleRate)
            core.process(channels, channelCount: channelCount, frameCount: frameCount, release: release, makeup: makeup) { level in
                guard level > kneeStart else { return 1 }
                return min(1, pow(10, curve.outputDB(20 * log10(level)) / 20) / level * (1 - 1e-6))
            }
        }
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.legacyLimiter",
        name: "Legacy Limiter",
        category: .volumeCompression,
        summary: "Audacity 2.x limiter: soft or hard limiting or clipping with input gain and hold.",
        params: specs,
        factoryPresets: [
            EffectPreset("Soft Limit −3 dB", numbers: ["type": 0, "gainLeft": 0, "gainRight": 0, "limit": -3, "hold": 10, "makeup": 0]),
            EffectPreset("Hard Limit −1 dB + Make-up", numbers: ["type": 1, "gainLeft": 0, "gainRight": 0, "limit": -1, "hold": 10, "makeup": 1]),
            EffectPreset("Warm Soft Clip", numbers: ["type": 2, "gainLeft": 3, "gainRight": 3, "limit": -3, "hold": 10, "makeup": 1]),
        ],
        isLegacy: true,
        response: { p, _ in
            let n = p.normalized(for: specs)
            let t = LimitType(rawValue: n.int("type")) ?? .softLimit
            let limit = n.number("limit")
            let makeup = n.int("makeup") == 1 ? -limit : 0
            let gain = n.number("gainLeft")
            let curve = DynamicsKit.LimiterCurve(ceilingDB: limit, kneeDB: t == .softLimit ? 6 : 0)
            return DynamicsKit.transferCurve(range: -40...0, outputRange: -40...6) { x in
                let xin = x + gain
                switch t {
                case .softLimit, .hardLimit:
                    return curve.outputDB(xin) + makeup
                case .hardClip:
                    return min(xin, limit) + makeup
                case .softClip:
                    let y = softClip(Float(Decibels.toLinear(xin)), limit: Float(Decibels.toLinear(limit)))
                    return Double(Decibels.fromLinear(y)) + makeup
                }
            }
        },
        offline: { DynamicsKit.RealtimeRenderer(LegacyLimiterProcessor(parameters: $0)) }
    )
}
