import Foundation

extension MeasureKit {
    /// Generate ▸ Noise (Audacity 3.7): white, pink (Paul Kellet's filter) or Brownian noise.
    ///
    /// Each channel gets its own deterministic random stream (seeded per channel), so stereo
    /// noise is decorrelated as in Audacity while renders stay reproducible.
    static let noiseDescriptor = EffectDescriptor(
        id: "sonique.noise",
        name: "Noise",
        category: .generator,
        kind: .generator,
        summary: "Generates white, pink or Brownian noise.",
        params: [
            ParamSpec("type", "Noise type", .choice(options: ["White", "Pink", "Brownian"], default: 0)),
            ParamSpec("amplitude", "Amplitude", .number(min: 0, max: 1, default: 0.8)),
        ],
        offline: { p in
            GeneratorProcessor(independentChannels: true) { setup, channel in
                NoiseSource(type: p.int("type"), amplitude: p.number("amplitude", 0.8), sampleRate: setup.sampleRate, seed: 0x5EED_0000_0000_0001 &+ UInt64(channel) &* 0x9E37_79B9)
            }
        })

    /// Generate ▸ Silence.
    static let silenceDescriptor = EffectDescriptor(
        id: "sonique.silence",
        name: "Silence",
        category: .generator,
        kind: .generator,
        summary: "Generates digital silence of the requested duration.",
        params: [],
        offline: { _ in GeneratorProcessor { _, _ in SilenceSource() } })

    final class SilenceSource: GeneratorSource {
        func render(_ out: UnsafeMutableBufferPointer<Float>, startFrame: Int64) {
            out.base.update(repeating: 0, count: out.count)
        }
    }

    /// White, pink and Brownian noise with Audacity's algorithms and scalings.
    final class NoiseSource: GeneratorSource {
        enum Kind: Int { case white, pink, brownian }

        private let kind: Kind
        private let amplitude: Float
        private var random: FastRandom
        // Paul Kellet "instrumentation grade" pink filter state.
        private var b0: Float = 0, b1: Float = 0, b2: Float = 0, b3: Float = 0
        private var b4: Float = 0, b5: Float = 0, b6: Float = 0
        // Brownian leaky integrator.
        private var y: Float = 0
        private let leakage: Float
        private let scaling: Float

        init(type: Int, amplitude: Double, sampleRate: Double, seed: UInt64) {
            kind = Kind(rawValue: type) ?? .white
            self.amplitude = Float(amplitude)
            random = FastRandom(seed: seed)
            let leak = (sampleRate - 144) / sampleRate
            leakage = Float(min(max(leak, 0), 0.9999))
            scaling = Float(max(9 / sqrt(sampleRate), 0.01))
        }

        func render(_ out: UnsafeMutableBufferPointer<Float>, startFrame: Int64) {
            let dst = out.base
            let n = out.count
            let amp = amplitude
            switch kind {
            case .white:
                for i in 0..<n { dst[i] = amp * random.bipolar() }
            case .pink:
                // 0.129 is Audacity's experimental normalization; the clamp guarantees |x| ≤ amp.
                let a = amp * 0.129
                for i in 0..<n {
                    let white = random.bipolar()
                    b0 = 0.99886 * b0 + white * 0.0555179
                    b1 = 0.99332 * b1 + white * 0.0750759
                    b2 = 0.96900 * b2 + white * 0.1538520
                    b3 = 0.86650 * b3 + white * 0.3104856
                    b4 = 0.55000 * b4 + white * 0.5329522
                    b5 = -0.7616 * b5 - white * 0.0168980
                    let pink = b0 + b1 + b2 + b3 + b4 + b5 + b6 + white * 0.5362
                    b6 = white * 0.115926
                    dst[i] = min(max(a * pink, -amp), amp)
                }
            case .brownian:
                for i in 0..<n {
                    let white = random.bipolar()
                    let z = leakage * y + white * scaling
                    y = abs(z) > 1 ? leakage * y - white * scaling : z
                    dst[i] = amp * y
                }
            }
        }
    }
}
