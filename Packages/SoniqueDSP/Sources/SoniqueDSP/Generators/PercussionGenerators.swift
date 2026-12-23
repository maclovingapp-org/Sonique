import Accelerate
import Foundation

extension MeasureKit {
    /// Generate ▸ Pluck (Audacity 3.7): a Karplus-Strong plucked string.
    static let pluckDescriptor = EffectDescriptor(
        id: "sonique.pluck",
        name: "Pluck",
        category: .generator,
        kind: .generator,
        summary: "Generates a synthesized plucked-string tone (Karplus-Strong).",
        params: [
            ParamSpec("pitch", "Pluck MIDI pitch", .integer(min: 1, max: 120, default: 60)),
            ParamSpec("fade", "Fade-out type", .choice(options: ["Abrupt", "Gradual"], default: 0),
                      help: "Abrupt ends at −20 dB; Gradual decays to −60 dB by the end."),
            MeasureKit.durationParam(default: 1, max: 60, help: "Length of the pluck (60 s maximum)."),
        ],
        intrinsicDuration: { p, _ in min(p.number("duration", 1), 60) },
        offline: { p in
            GeneratorProcessor { setup, _ in
                let frames = Int(min(Double(setup.totalFrames), 60 * setup.sampleRate))
                return BufferSource(KarplusStrong.pluck(frequency: Pitch.frequency(midiNote: Double(p.int("pitch", 60))), frames: frames,
                                                        sampleRate: setup.sampleRate, finalAmplitude: p.int("fade") == 1 ? 0.001 : 0.1))
            }
        })

    /// Generate ▸ Risset Drum (Audacity 3.7): Jean-Claude Risset's inharmonic drum.
    static let rissetDrumDescriptor = EffectDescriptor(
        id: "sonique.rissetDrum",
        name: "Risset Drum",
        category: .generator,
        kind: .generator,
        summary: "Generates a realistic drum sound from inharmonic partials and a noise band.",
        params: [
            ParamSpec("frequency", "Frequency", .number(min: 50, max: 2000, default: 100, unit: .hertz, scale: .logarithmic)),
            ParamSpec("decay", "Decay", .number(min: 0.125, max: 10, default: 2, unit: .seconds),
                      help: "Length of the drum; the tone decays by 80 dB over this time."),
            ParamSpec("centerFrequency", "Center frequency of noise", .number(min: 100, max: 5000, default: 500, unit: .hertz, scale: .logarithmic)),
            ParamSpec("bandwidth", "Width of noise band", .number(min: 10, max: 1000, default: 400, unit: .hertz)),
            ParamSpec("noiseMix", "Amount of noise in mix", .number(min: 0, max: 100, default: 25, unit: .percent)),
            ParamSpec("amplitude", "Amplitude", .number(min: 0.0001, max: 1, default: 0.8)),
        ],
        intrinsicDuration: { p, _ in p.number("decay", 2) },
        offline: { p in
            GeneratorProcessor { setup, _ in
                let decay = min(max(p.number("decay", 2), 0.125), 10)
                let frames = Int(min(Double(setup.totalFrames), decay * setup.sampleRate))
                return BufferSource(RissetDrum.render(
                    frequency: p.number("frequency", 100), decay: decay, centerFrequency: p.number("centerFrequency", 500),
                    bandwidth: p.number("bandwidth", 400), noiseMix: p.number("noiseMix", 25) / 100,
                    amplitude: p.number("amplitude", 0.8), frames: frames, sampleRate: setup.sampleRate))
            }
        })

    /// Serves a precomputed buffer; frames past its end are silent.
    final class BufferSource: GeneratorSource {
        private let samples: [Float]
        init(_ samples: [Float]) { self.samples = samples }

        func render(_ out: UnsafeMutableBufferPointer<Float>, startFrame: Int64) {
            out.base.update(repeating: 0, count: out.count)
            MeasureKit.mix(samples, at: 0, into: out, outStart: startFrame)
        }
    }

    /// Karplus-Strong string with an averaging loop filter and a first-order all-pass for exact
    /// fractional tuning (Jaffe & Smith 1983).
    enum KarplusStrong {
        /// Renders `frames` samples peak-normalized to 0.8. The loop gain is chosen so the
        /// envelope reaches `finalAmplitude` at the end.
        static func pluck(frequency: Double, frames: Int, sampleRate sr: Double, finalAmplitude: Double) -> [Float] {
            guard frames > 0 else { return [] }
            let f = min(max(frequency, 5), sr * 0.45)
            // Loop delay D = N + 0.5 (averaging) + frac (all-pass), frac kept in [0.1, 1.1).
            let d = sr / f - 0.5
            let n = max(Int(d - 0.1), 1)
            let frac = d - Double(n)
            let c = (1 - frac) / (1 + frac)
            let duration = Double(frames) / sr
            let loss = min(pow(min(max(finalAmplitude, 1e-6), 1), 1 / max(duration * f, 1)), 1)
            var random = FastRandom(seed: 0x9_1C4)
            var line = (0..<n).map { _ in Double(random.bipolar()) }
            let mean = line.reduce(0, +) / Double(n)
            for i in line.indices { line[i] -= mean }
            var out = [Float](repeating: 0, count: frames)
            var idx = 0
            var lastOut = 0.0, apX1 = 0.0, apY1 = 0.0
            for i in 0..<frames {
                let y = line[idx]
                out[i] = Float(y)
                let avg = 0.5 * (y + lastOut)
                lastOut = y
                let ap = c * avg + apX1 - c * apY1
                apX1 = avg
                apY1 = ap
                line[idx] = ap * loss
                idx += 1
                if idx == n { idx = 0 }
            }
            normalize(&out, peak: 0.8)
            return out
        }
    }

    /// Risset drum: an 80 dB exponential decay over `decay` seconds of a fundamental plus
    /// faster-decaying inharmonic partials (×1.6, ×2.2, ×2.3), mixed with a noise band made by
    /// ring-modulating low-passed noise (width `bandwidth`) with a sine at `centerFrequency`.
    enum RissetDrum {
        static func render(frequency: Double, decay: Double, centerFrequency: Double, bandwidth: Double, noiseMix: Double, amplitude: Double, frames: Int, sampleRate sr: Double) -> [Float] {
            guard frames > 0 else { return [] }
            let k = log(0.0001) / decay
            let lp = BiquadCoefficients.design(.lowPass, frequency: max(bandwidth / 2, 5), sampleRate: sr)
            var lpState = BiquadState(), lpState2 = BiquadState()
            var random = FastRandom(seed: 0x815_5E7)
            var tone = [Float](repeating: 0, count: frames)
            var noise = [Float](repeating: 0, count: frames)
            let w = 2 * Double.pi / sr
            for i in 0..<frames {
                let t = Double(i) / sr
                let env = exp(k * t)
                let env2 = exp(2 * k * t)
                let x = w * Double(i)
                let partials = 0.5 * sin(1.6 * frequency * x) + 0.33 * sin(2.2 * frequency * x) + 0.25 * sin(2.3 * frequency * x)
                tone[i] = Float(env * sin(frequency * x) + env2 * partials)
                let band = lpState2.tick(lpState.tick(Double(random.bipolar()), lp), lp)
                noise[i] = Float(env2 * band * sin(centerFrequency * x))
            }
            normalize(&tone, peak: 1)
            normalize(&noise, peak: 1)
            let mix = min(max(noiseMix, 0), 1)
            var out = [Float](repeating: 0, count: frames)
            vDSP.add(multiplication: (tone, Float(1 - mix)), multiplication: (noise, Float(mix)), result: &out)
            normalize(&out, peak: Float(amplitude))
            return out
        }
    }

    /// Scales `x` so its absolute peak equals `peak` (no-op for silence).
    static func normalize(_ x: inout [Float], peak: Float) {
        let m = VectorOps.peak(x, x.count)
        if m > 0 { VectorOps.scale(&x, x.count, by: peak / m) }
    }
}
