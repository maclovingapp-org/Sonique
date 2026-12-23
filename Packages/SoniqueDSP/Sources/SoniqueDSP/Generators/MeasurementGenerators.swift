import Accelerate
import Foundation

extension MeasureKit {
    /// Sweep (Sonique): a linear or logarithmic (exponential, Farina) sine sweep for
    /// measurements, with raised-cosine fades.
    static let sweepDescriptor = EffectDescriptor(
        id: "sonique.sweep",
        name: "Sweep",
        category: .generator,
        kind: .generator,
        summary: "Generates a linear or logarithmic sine sweep for acoustic and system measurements.",
        params: [
            ParamSpec("type", "Sweep type", .choice(options: ["Linear", "Logarithmic"], default: 1),
                      help: "A logarithmic sweep spends equal time per octave (pink energy). Convolving the recording with its inverse filter (the time-reversed sweep with a −6 dB/octave amplitude tilt) yields the impulse response and separates harmonic distortion."),
            ParamSpec("startFrequency", "Start frequency", .number(min: 1, max: 100_000, default: 20, unit: .hertz, scale: .logarithmic)),
            ParamSpec("endFrequency", "End frequency", .number(min: 1, max: 100_000, default: 20_000, unit: .hertz, scale: .logarithmic)),
            ParamSpec("amplitude", "Amplitude", .number(min: 0, max: 1, default: 0.5)),
            ParamSpec("fadeIn", "Fade in", .number(min: 0, max: 1000, default: 10, unit: .milliseconds)),
            ParamSpec("fadeOut", "Fade out", .number(min: 0, max: 1000, default: 10, unit: .milliseconds)),
            MeasureKit.durationParam(default: 10),
        ],
        intrinsicDuration: { p, _ in p.number("duration", 10) },
        offline: { p in
            GeneratorProcessor { setup, _ in
                SweepSource(setup: setup, logarithmic: p.int("type", 1) == 1, startFrequency: p.number("startFrequency", 20),
                            endFrequency: p.number("endFrequency", 20_000), amplitude: p.number("amplitude", 0.5),
                            fadeIn: p.number("fadeIn", 10) / 1000, fadeOut: p.number("fadeOut", 10) / 1000)
            }
        })

    /// Analytic-phase sine sweep. Phase is evaluated in closed form per sample (no drift).
    final class SweepSource: GeneratorSource {
        private let sampleRate: Double
        private let totalFrames: Int64
        private let duration: Double
        private let f1: Double, f2: Double
        private let logarithmic: Bool
        private let amplitude: Float
        private let fadeInFrames: Double, fadeOutFrames: Double
        private var args: [Float] = []

        init(setup: GeneratorSetup, logarithmic: Bool, startFrequency: Double, endFrequency: Double, amplitude: Double, fadeIn: Double, fadeOut: Double) {
            sampleRate = setup.sampleRate
            totalFrames = setup.totalFrames
            duration = max(setup.duration, 1e-9)
            let nyquist = setup.sampleRate * 0.4999
            f1 = min(max(startFrequency, 1e-3), nyquist)
            f2 = min(max(endFrequency, 1e-3), nyquist)
            self.logarithmic = logarithmic && abs(log(f2 / f1)) > 1e-9
            self.amplitude = Float(amplitude)
            let half = Double(setup.totalFrames) / 2
            fadeInFrames = min(fadeIn * setup.sampleRate, half)
            fadeOutFrames = min(fadeOut * setup.sampleRate, half)
        }

        /// Phase in cycles at time `t` seconds.
        func cycles(at t: Double) -> Double {
            if logarithmic {
                let r = log(f2 / f1)
                return f1 * duration / r * (exp(t / duration * r) - 1)
            }
            return f1 * t + (f2 - f1) * t * t / (2 * duration)
        }

        /// Instantaneous frequency (Hz) at `t` seconds.
        func frequency(at t: Double) -> Double {
            logarithmic ? f1 * exp(t / duration * log(f2 / f1)) : f1 + (f2 - f1) * t / duration
        }

        func render(_ out: UnsafeMutableBufferPointer<Float>, startFrame: Int64) {
            let n = out.count
            if args.count < n { args = [Float](repeating: 0, count: n) }
            for i in 0..<n {
                let c = cycles(at: Double(startFrame + Int64(i)) / sampleRate)
                args[i] = Float(2 * (c - c.rounded(.down)))
            }
            var count = Int32(n)
            args.withBase { vvsinpif(out.base, $0, &count) }
            VectorOps.scale(out.base, n, by: amplitude)
            let last = Double(totalFrames - 1)
            for i in 0..<n {
                let k = Double(startFrame + Int64(i))
                if k < fadeInFrames { out[i] *= Float(0.5 - 0.5 * cos(Double.pi * k / fadeInFrames)) }
                if last - k < fadeOutFrames { out[i] *= Float(0.5 - 0.5 * cos(Double.pi * (last - k) / fadeOutFrames)) }
            }
        }
    }

    /// Impulse (Sonique): a single unit impulse at the start, or a train of `count` impulses.
    static let impulseDescriptor = EffectDescriptor(
        id: "sonique.impulse",
        name: "Impulse",
        category: .generator,
        kind: .generator,
        summary: "Generates a single-sample impulse or a regular impulse train.",
        params: [
            ParamSpec("mode", "Mode", .choice(options: ["Single impulse", "Impulse train"], default: 0)),
            ParamSpec("amplitude", "Amplitude", .number(min: 0, max: 1, default: 0.8)),
            ParamSpec("interval", "Interval", .number(min: 0.001, max: 60, default: 1, unit: .seconds), help: "Time between impulses in a train."),
            ParamSpec("count", "Number of impulses", .integer(min: 1, max: 100_000, default: 10)),
        ],
        intrinsicDuration: { p, _ in
            p.int("mode") == 1 ? Double(max(p.int("count", 10), 1)) * p.number("interval", 1) : nil
        },
        offline: { p in
            GeneratorProcessor { setup, _ in
                let train = p.int("mode") == 1
                return ImpulseSource(sampleRate: setup.sampleRate, amplitude: Float(p.number("amplitude", 0.8)),
                                     interval: p.number("interval", 1), count: train ? max(p.int("count", 10), 1) : 1)
            }
        })

    final class ImpulseSource: GeneratorSource {
        private let sampleRate: Double
        private let amplitude: Float
        private let interval: Double
        private let count: Int

        init(sampleRate: Double, amplitude: Float, interval: Double, count: Int) {
            self.sampleRate = sampleRate
            self.amplitude = amplitude
            self.interval = max(interval, 1 / sampleRate)
            self.count = count
        }

        /// Frame of impulse `k`.
        func frame(of k: Int) -> Int64 { Int64((Double(k) * interval * sampleRate).rounded()) }

        func render(_ out: UnsafeMutableBufferPointer<Float>, startFrame: Int64) {
            out.base.update(repeating: 0, count: out.count)
            let end = startFrame + Int64(out.count)
            let first = max(Int((Double(startFrame) / (interval * sampleRate)).rounded(.down)) - 1, 0)
            var k = first
            while k < count {
                let f = frame(of: k)
                if f >= end { break }
                if f >= startFrame { out[Int(f - startFrame)] = amplitude }
                k += 1
            }
        }
    }

    /// Sample Data Import: builds audio from a list of sample values (text or CSV).
    static let sampleDataImportDescriptor = EffectDescriptor(
        id: "sonique.sampleDataImport",
        name: "Sample Data Import",
        category: .generator,
        kind: .generator,
        summary: "Creates audio from numeric sample values pasted as text or CSV.",
        params: [
            ParamSpec("data", "Sample data", .text(default: "0"),
                      help: "Sample values (−1…1) separated by spaces, commas, semicolons or new lines."),
            ParamSpec("invalid", "Invalid data handling", .choice(options: ["Throw error", "Read as zero"], default: 0)),
        ],
        intrinsicDuration: { p, rate in
            let count = (try? parseSampleData(p.text("data", "0"), invalidAsZero: true).count) ?? 0
            return Double(max(count, 1)) / rate
        },
        offline: { p in
            GeneratorProcessor { _, _ in
                BufferSource(try parseSampleData(p.text("data", "0"), invalidAsZero: p.int("invalid") == 1))
            }
        })

    /// Parses whitespace/comma/semicolon separated numbers.
    public static func parseSampleData(_ text: String, invalidAsZero: Bool) throws -> [Float] {
        let separators = CharacterSet(charactersIn: ",;").union(.whitespacesAndNewlines)
        let tokens = text.components(separatedBy: separators).filter { !$0.isEmpty }
        var values = [Float]()
        values.reserveCapacity(tokens.count)
        for (i, token) in tokens.enumerated() {
            if let v = Double(token), v.isFinite {
                values.append(Float(v))
            } else if invalidAsZero {
                values.append(0)
            } else {
                throw GenerationError.invalidSampleData(token: token, index: i)
            }
        }
        return values
    }
}
