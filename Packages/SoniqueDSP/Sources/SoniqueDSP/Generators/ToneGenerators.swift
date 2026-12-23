import Accelerate
import Foundation

extension MeasureKit {
    /// Generate ▸ Tone (Audacity 3.7): sine, square, sawtooth, square (no alias), triangle.
    static let toneDescriptor = EffectDescriptor(
        id: "sonique.tone",
        name: "Tone",
        category: .generator,
        kind: .generator,
        summary: "Generates a steady tone of the chosen waveform, frequency and amplitude.",
        params: [
            ParamSpec("waveform", "Waveform", .choice(options: Waveform.names, default: 0)),
            ParamSpec("frequency", "Frequency", .number(min: 1, max: 100_000, default: 440, unit: .hertz, scale: .logarithmic),
                      help: "Clamped just below the Nyquist frequency of the track."),
            ParamSpec("amplitude", "Amplitude", .number(min: 0, max: 1, default: 0.8)),
        ],
        offline: { p in
            GeneratorProcessor { setup, _ in
                ToneSource(setup: setup, waveform: p.int("waveform"), startFrequency: p.number("frequency", 440), endFrequency: p.number("frequency", 440),
                           startAmplitude: p.number("amplitude", 0.8), endAmplitude: p.number("amplitude", 0.8), logarithmic: false)
            }
        })

    /// Generate ▸ Chirp (Audacity 3.7): a tone whose frequency and amplitude glide over time.
    static let chirpDescriptor = EffectDescriptor(
        id: "sonique.chirp",
        name: "Chirp",
        category: .generator,
        kind: .generator,
        summary: "Generates a tone that glides between two frequencies and amplitudes.",
        params: [
            ParamSpec("waveform", "Waveform", .choice(options: Waveform.names, default: 0)),
            ParamSpec("startFrequency", "Start frequency", .number(min: 1, max: 100_000, default: 440, unit: .hertz, scale: .logarithmic), group: "Frequency"),
            ParamSpec("endFrequency", "End frequency", .number(min: 1, max: 100_000, default: 1320, unit: .hertz, scale: .logarithmic), group: "Frequency"),
            ParamSpec("startAmplitude", "Start amplitude", .number(min: 0, max: 1, default: 0.8), group: "Amplitude"),
            ParamSpec("endAmplitude", "End amplitude", .number(min: 0, max: 1, default: 0.1), group: "Amplitude"),
            ParamSpec("interpolation", "Interpolation", .choice(options: ["Linear", "Logarithmic"], default: 0),
                      help: "How the frequency moves from start to end; amplitude always changes linearly."),
            MeasureKit.durationParam(default: 30),
        ],
        intrinsicDuration: { p, _ in p.number("duration", 30) },
        offline: { p in
            GeneratorProcessor { setup, _ in
                ToneSource(setup: setup, waveform: p.int("waveform"), startFrequency: p.number("startFrequency", 440), endFrequency: p.number("endFrequency", 1320),
                           startAmplitude: p.number("startAmplitude", 0.8), endAmplitude: p.number("endAmplitude", 0.1), logarithmic: p.int("interpolation") == 1)
            }
        })

    /// Renders Tone and Chirp. Frequency and amplitude are interpolated over the whole region
    /// (sample index / total frames), exactly like Audacity's ToneGen.
    final class ToneSource: GeneratorSource {
        private var oscillator: Oscillator
        private let sampleRate: Double
        private let total: Double
        private let f0: Double, f1: Double
        private let a0: Double, a1: Double
        private let logarithmic: Bool

        init(setup: GeneratorSetup, waveform: Int, startFrequency: Double, endFrequency: Double, startAmplitude: Double, endAmplitude: Double, logarithmic: Bool) {
            oscillator = Oscillator(waveform: Waveform(rawValue: waveform) ?? .sine)
            sampleRate = setup.sampleRate
            total = Double(max(setup.totalFrames, 1))
            let nyquist = setup.sampleRate * 0.4999
            f0 = min(max(startFrequency, 1e-3), nyquist)
            f1 = min(max(endFrequency, 1e-3), nyquist)
            a0 = startAmplitude
            a1 = endAmplitude
            self.logarithmic = logarithmic
        }

        /// Instantaneous frequency (Hz) at `frame`.
        func frequency(at frame: Int64) -> Double {
            let frac = Double(frame) / total
            if logarithmic { return exp(log(f0) + (log(f1) - log(f0)) * frac) }
            return f0 + (f1 - f0) * frac
        }

        func render(_ out: UnsafeMutableBufferPointer<Float>, startFrame: Int64) {
            let rate = sampleRate
            if f0 == f1 {
                let inc = f0 / rate
                oscillator.render(out) { _ in inc }
            } else {
                oscillator.render(out) { frequency(at: startFrame + Int64($0)) / rate }
            }
            let n = out.count
            if a0 == a1 {
                VectorOps.scale(out.base, n, by: Float(a0))
            } else {
                let g0 = a0 + (a1 - a0) * Double(startFrame) / total
                let g1 = a0 + (a1 - a0) * Double(startFrame + Int64(n)) / total
                VectorOps.rampMultiply(out.base, out.base, n, from: Float(g0), to: Float(g1))
            }
        }
    }
}
