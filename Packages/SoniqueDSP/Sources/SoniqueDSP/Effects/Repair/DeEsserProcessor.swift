import Foundation

/// De-esser: a split-band compressor on the sibilance band.
///
/// A constant-peak band-pass isolates the band and its exact complement (x − band, a notch)
/// carries the rest, so with no reduction the output equals the input. The band's level
/// (linked across channels, 1 ms attack / 60 ms release) drives a compressor whose gain is
/// applied to the band only, limited to "Maximum reduction".
public final class DeEsserProcessor: RealtimeProcessor, @unchecked Sendable {
    private enum P: Int { case threshold, frequency, bandwidth, ratio, maxReduction }

    static let specs: [ParamSpec] = [
        ParamSpec("threshold", "Threshold", .number(min: -60, max: 0, default: -30, unit: .decibels)),
        ParamSpec("frequency", "Frequency", .number(min: 2000, max: 16_000, default: 6000, unit: .hertz, scale: .logarithmic)),
        ParamSpec("bandwidth", "Bandwidth", .number(min: 0.2, max: 3, default: 1, unit: .octaves)),
        ParamSpec("ratio", "Ratio", .number(min: 1, max: 20, default: 4, unit: .ratio)),
        ParamSpec("maxReduction", "Maximum reduction", .number(min: 0, max: 30, default: 12, unit: .decibels)),
    ]

    private let bank = AtomicParameterBank(count: DeEsserProcessor.specs.count)
    private var sampleRate = 48_000.0
    private var channelCapacity = 0
    private var states: UnsafeMutablePointer<BiquadState>?
    private var bands: UnsafeMutablePointer<Double>?
    private var envelope = 0.0
    private var designed = (-1.0, -1.0, -1.0)
    private var bandPass = BiquadCoefficients.identity

    public init(parameters: EffectParameters) {
        DynamicsKit.store(parameters, specs: DeEsserProcessor.specs, into: bank)
    }

    deinit {
        states?.deallocate()
        bands?.deallocate()
    }

    private func value(_ p: P) -> Double { bank.load(p.rawValue) }

    /// Q of a band-pass spanning `octaves`.
    static func q(octaves: Double) -> Double {
        let r = pow(2, max(octaves, 0.05))
        return r.squareRoot() / (r - 1)
    }

    static func bandPass(frequency: Double, octaves: Double, sampleRate: Double) -> BiquadCoefficients {
        .design(.bandPass, frequency: min(frequency, sampleRate * 0.45), sampleRate: sampleRate, q: q(octaves: octaves))
    }

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        self.sampleRate = sampleRate
        states?.deallocate()
        bands?.deallocate()
        channelCapacity = max(channelCount, 1)
        bands = DynamicsKit.allocateZeroed(Double.self, channelCapacity)
        let s = UnsafeMutablePointer<BiquadState>.allocate(capacity: channelCapacity)
        s.initialize(repeating: BiquadState(), count: channelCapacity)
        states = s
        designed = (-1, -1, -1)
        envelope = 0
    }

    public func setParameters(_ parameters: EffectParameters) {
        DynamicsKit.store(parameters, specs: DeEsserProcessor.specs, into: bank)
    }

    public func reset() {
        if let states { for c in 0..<channelCapacity { states[c].reset() } }
        envelope = 0
    }

    public func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        guard let states else { return }
        let chans = min(channelCount, channelCapacity)
        let key = (value(.frequency), value(.bandwidth), sampleRate)
        if key != designed {
            designed = key
            bandPass = DeEsserProcessor.bandPass(frequency: key.0, octaves: key.1, sampleRate: sampleRate)
        }
        let gc = DynamicsKit.GainComputer(thresholdDB: value(.threshold), ratio: value(.ratio), kneeDB: 3)
        let maxReduction = value(.maxReduction)
        let attack = DynamicsKit.onePole(seconds: 0.001, sampleRate: sampleRate)
        let release = DynamicsKit.onePole(seconds: 0.060, sampleRate: sampleRate)
        guard let bands else { return }
        for i in 0..<frameCount {
            var level = 0.0
            for c in 0..<chans {
                let band = states[c].tick(Double(channels[c][i]), bandPass)
                bands[c] = band
                level = max(level, abs(band))
            }
            let coeff = level > envelope ? attack : release
            envelope = level + coeff * (envelope - level)
            let reduction = min(-gc.gainDB(20 * log10(max(envelope, 1e-10))), maxReduction)
            let g = pow(10, -reduction / 20)
            // x = rest + band ⇒ output = x − band·(1 − g).
            for c in 0..<chans { channels[c][i] -= Float(bands[c] * (1 - g)) }
        }
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.deEsser",
        name: "De-esser",
        category: .noiseRepair,
        summary: "Tames harsh \u{201C}s\u{201D} and \u{201C}t\u{201D} sounds by compressing only the sibilance band.",
        params: specs,
        factoryPresets: [
            EffectPreset("Female Voice", numbers: ["threshold": -30, "frequency": 7500, "bandwidth": 1, "ratio": 4, "maxReduction": 12]),
            EffectPreset("Male Voice", numbers: ["threshold": -30, "frequency": 5500, "bandwidth": 1, "ratio": 4, "maxReduction": 12]),
            EffectPreset("Gentle", numbers: ["threshold": -25, "frequency": 6000, "bandwidth": 1.5, "ratio": 2, "maxReduction": 6]),
            EffectPreset("Aggressive", numbers: ["threshold": -40, "frequency": 6500, "bandwidth": 1, "ratio": 10, "maxReduction": 20]),
        ],
        realtime: { DeEsserProcessor(parameters: $0) },
        response: { p, sr in
            let n = p.normalized(for: specs)
            let bp = bandPass(frequency: n.number("frequency"), octaves: n.number("bandwidth"), sampleRate: sr)
            let g = pow(10, -n.number("maxReduction") / 20)
            return DynamicsKit.frequencyResponse(sampleRate: sr, yRange: -30...6) { f in
                // |1 − (1 − g)·H_bp(f)|: the response at full reduction.
                let w = 2 * Double.pi * f / sr
                let (c1, s1, c2, s2) = (cos(w), sin(w), cos(2 * w), sin(2 * w))
                let nr = bp.b0 + bp.b1 * c1 + bp.b2 * c2, ni = -(bp.b1 * s1 + bp.b2 * s2)
                let dr = 1 + bp.a1 * c1 + bp.a2 * c2, di = -(bp.a1 * s1 + bp.a2 * s2)
                let den = dr * dr + di * di
                let hr = (nr * dr + ni * di) / den, hi = (ni * dr - nr * di) / den
                let yr = 1 - (1 - g) * hr, yi = -(1 - g) * hi
                return 10 * log10(max(yr * yr + yi * yi, 1e-30))
            }
        },
        offline: { DynamicsKit.RealtimeRenderer(DeEsserProcessor(parameters: $0)) }
    )
}
