import Foundation

extension DynamicsKit {
    /// IIR design from analog prototypes (Butterworth, Chebyshev I, Chebyshev II) via the
    /// pre-warped bilinear transform, factored into biquad sections — as Audacity's
    /// Classic Filters (`ScienFilter.cpp`).
    public enum ClassicFilterDesign {
        public enum Family: Int, Sendable, CaseIterable {
            case butterworth, chebyshevI, chebyshevII
        }

        private struct Complex {
            var re: Double
            var im: Double
            var magnitudeSquared: Double { re * re + im * im }
            var reciprocal: Complex {
                let m = magnitudeSquared
                return Complex(re: re / m, im: -im / m)
            }
        }

        /// Biquad sections of the digital filter.
        /// - Parameters:
        ///   - order: 1…10.
        ///   - cutoff: Hz. Butterworth: −3 dB point; Chebyshev I: passband edge (−ripple);
        ///     Chebyshev II: stopband edge (−attenuation).
        public static func sections(family: Family, highPass: Bool, order: Int, cutoff: Double, sampleRate: Double,
                                    passbandRippleDB: Double = 1, stopbandAttenuationDB: Double = 30) -> [BiquadCoefficients] {
            let n = min(max(order, 1), 10)
            let fc = min(max(cutoff, 1), sampleRate * 0.499)
            let k = tan(Double.pi * fc / sampleRate)
            var mu = 0.0
            var epsilon = 0.0
            switch family {
            case .butterworth:
                break
            case .chebyshevI:
                epsilon = sqrt(pow(10, max(passbandRippleDB, 0.001) / 10) - 1)
                mu = asinh(1 / epsilon) / Double(n)
            case .chebyshevII:
                let e = 1 / sqrt(pow(10, max(stopbandAttenuationDB, 0.1) / 10) - 1)
                mu = asinh(1 / e) / Double(n)
            }
            var out: [BiquadCoefficients] = []
            // Conjugate pole pairs (θ < π/2), then the real pole for odd orders.
            for i in 1...((n + 1) / 2) {
                let theta = Double.pi * Double(2 * i - 1) / Double(2 * n)
                let isReal = n % 2 == 1 && i == (n + 1) / 2
                var pole: Complex
                switch family {
                case .butterworth:
                    pole = Complex(re: -sin(theta), im: cos(theta))
                case .chebyshevI:
                    pole = Complex(re: -sinh(mu) * sin(theta), im: cosh(mu) * cos(theta))
                case .chebyshevII:
                    pole = Complex(re: -sinh(mu) * sin(theta), im: cosh(mu) * cos(theta)).reciprocal
                }
                if isReal { pole.im = 0 }
                // Finite zero (Chebyshev II only): s = ±j / cos θ, i.e. ωz² = 1/cos²θ.
                let zeroSquared: Double? = family == .chebyshevII && !isReal ? 1 / (cos(theta) * cos(theta)) : nil
                if highPass { pole = pole.reciprocal }
                if isReal {
                    // D(s) = s − p ; N(s) = 1 (LP) or s (HP).
                    let a1 = 1.0, a0 = -pole.re
                    let (b1, b0) = highPass ? (1.0, 0.0) : (0.0, 1.0)
                    out.append(bilinearFirstOrder(b1: b1, b0: b0, a1: a1, a0: a0, k: k))
                } else {
                    let a2 = 1.0, a1 = -2 * pole.re, a0 = pole.magnitudeSquared
                    var b2 = 0.0, b1 = 0.0, b0 = 0.0
                    if let wz2 = zeroSquared {
                        b2 = 1
                        b0 = highPass ? 1 / wz2 : wz2
                    } else if highPass {
                        b2 = 1
                    } else {
                        b0 = 1
                    }
                    out.append(bilinear(b: (b2, b1, b0), a: (a2, a1, a0), k: k))
                }
            }
            // Normalize the passband gain (DC for low-pass, Nyquist for high-pass).
            var target = 1.0
            if family == .chebyshevI && n % 2 == 0 { target = 1 / sqrt(1 + epsilon * epsilon) }
            let z: Double = highPass ? -1 : 1
            var g = 1.0
            for s in out {
                let num = s.b0 + s.b1 * z + s.b2 * z * z
                let den = 1 + s.a1 * z + s.a2 * z * z
                g *= num / den
            }
            if abs(g) > 1e-300, !out.isEmpty {
                let scale = target / g
                out[0].b0 *= scale
                out[0].b1 *= scale
                out[0].b2 *= scale
            }
            return out
        }

        /// Bilinear transform of N(s)/D(s) (second order) with s = (1/K)(1 − z⁻¹)/(1 + z⁻¹).
        private static func bilinear(b: (Double, Double, Double), a: (Double, Double, Double), k: Double) -> BiquadCoefficients {
            func poly(_ c: (Double, Double, Double)) -> (Double, Double, Double) {
                let (c2, c1, c0) = c
                return (c2 + c1 * k + c0 * k * k, -2 * c2 + 2 * c0 * k * k, c2 - c1 * k + c0 * k * k)
            }
            let (n0, n1, n2) = poly(b)
            let (d0, d1, d2) = poly(a)
            return BiquadCoefficients(b0: n0 / d0, b1: n1 / d0, b2: n2 / d0, a1: d1 / d0, a2: d2 / d0)
        }

        private static func bilinearFirstOrder(b1: Double, b0: Double, a1: Double, a0: Double, k: Double) -> BiquadCoefficients {
            let n0 = b1 + b0 * k, n1 = -b1 + b0 * k
            let d0 = a1 + a0 * k, d1 = -a1 + a0 * k
            return BiquadCoefficients(b0: n0 / d0, b1: n1 / d0, b2: 0, a1: d1 / d0, a2: 0)
        }
    }
}

/// Classic Filters (Audacity's `ScienFilter.cpp`): Butterworth, Chebyshev type I and
/// Chebyshev type II low/high-pass filters of order 1–10.
public final class ClassicFilterProcessor: DynamicsKit.SectionFilterProcessor, @unchecked Sendable {
    public init(parameters: EffectParameters) {
        super.init(parameters: parameters, specs: ClassicFilterProcessor.specs, maxSections: 5, design: ClassicFilterProcessor.design)
    }

    static let specs: [ParamSpec] = [
        ParamSpec("type", "Filter Type", .choice(options: ["Butterworth", "Chebyshev Type I", "Chebyshev Type II"], default: 0)),
        ParamSpec("subtype", "Subtype", .choice(options: ["Lowpass", "Highpass"], default: 0)),
        ParamSpec("order", "Order", .integer(min: 1, max: 10, default: 1)),
        ParamSpec("cutoff", "Cutoff", .number(min: 1, max: 96_000, default: 1000, unit: .hertz, scale: .logarithmic)),
        ParamSpec("passbandRipple", "Maximum Passband Attenuation", .number(min: 0.01, max: 100, default: 1, unit: .decibels),
                  help: "Passband ripple of the Chebyshev Type I filter."),
        ParamSpec("stopbandAttenuation", "Minimum Stopband Attenuation", .number(min: 1, max: 100, default: 30, unit: .decibels),
                  help: "Stopband attenuation of the Chebyshev Type II filter."),
    ]

    @Sendable static func design(_ p: EffectParameters, _ sampleRate: Double) -> DynamicsKit.SectionDesign {
        let family = DynamicsKit.ClassicFilterDesign.Family(rawValue: p.int("type")) ?? .butterworth
        let secs = DynamicsKit.ClassicFilterDesign.sections(
            family: family, highPass: p.int("subtype") == 1, order: p.int("order", 1), cutoff: p.number("cutoff", 1000),
            sampleRate: sampleRate, passbandRippleDB: p.number("passbandRipple", 1), stopbandAttenuationDB: p.number("stopbandAttenuation", 30))
        return DynamicsKit.SectionDesign(sections: secs)
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.classicFilters",
        name: "Classic Filters",
        category: .eqFilters,
        summary: "Butterworth and Chebyshev low-pass and high-pass filters with selectable order.",
        params: specs,
        factoryPresets: [
            EffectPreset("Steep Low-pass 8 kHz", numbers: ["type": 1, "subtype": 0, "order": 8, "cutoff": 8000, "passbandRipple": 0.5]),
            EffectPreset("Gentle High-pass 60 Hz", numbers: ["type": 0, "subtype": 1, "order": 2, "cutoff": 60]),
            EffectPreset("Anti-alias 16 kHz", numbers: ["type": 2, "subtype": 0, "order": 10, "cutoff": 18_000, "stopbandAttenuation": 60]),
        ],
        realtime: { ClassicFilterProcessor(parameters: $0) },
        response: { p, sr in
            let d = design(p.normalized(for: specs), sr)
            return DynamicsKit.frequencyResponse(sampleRate: sr, yRange: -100...6) { d.magnitudeDB(at: $0, sampleRate: sr) }
        },
        offline: { DynamicsKit.RealtimeRenderer(ClassicFilterProcessor(parameters: $0)) }
    )
}
