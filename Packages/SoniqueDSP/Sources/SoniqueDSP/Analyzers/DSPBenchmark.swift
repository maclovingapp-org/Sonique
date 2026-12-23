import Foundation

extension MeasureKit {
    /// DSP throughput measurements (Tools ▸ Benchmark, DSP part).
    public enum DSPBenchmark {
        public struct Measurement: Sendable, Hashable {
            public var name: String
            /// Audio samples processed per second of wall-clock time.
            public var samplesPerSecond: Double
            /// `samplesPerSecond / sampleRate`: how many mono streams run in real time.
            public var realtimeFactor: Double
            public var iterations: Int
        }

        /// Runs the FFT, biquad and resampler loops for about `seconds` each.
        public static func run(seconds: Double, sampleRate: Double) -> [Measurement] {
            let budget = max(seconds, 0.005)
            let block = 4096
            var input = [Float](repeating: 0, count: block)
            var random = FastRandom(seed: 42)
            for i in 0..<block { input[i] = random.bipolar() * 0.5 }

            let fft = RealFFT(size: block)
            var re = [Float](repeating: 0, count: block / 2 + 1), im = re
            let fftResult = measure("FFT 4096 (forward)", seconds: budget, sampleRate: sampleRate, samplesPerIteration: block) {
                input.withBase { fft.forward($0, real: &re, imag: &im) }
            }

            var state = BiquadState()
            let coefficients = BiquadCoefficients.design(.peaking, frequency: 1000, sampleRate: sampleRate, q: 1, gainDB: 6)
            var work = input
            let biquadResult = measure("Biquad (peaking EQ)", seconds: budget, sampleRate: sampleRate, samplesPerIteration: block) {
                work.withMutableBase { state.process($0, count: block, coefficients) }
            }

            let resampler = SincResampler(ratio: 48_000.0 / 44_100.0, quality: .high)
            var output = [Float]()
            output.reserveCapacity(block * 2)
            let resamplerResult = measure("Sinc resampler 44.1→48 kHz (high)", seconds: budget, sampleRate: sampleRate, samplesPerIteration: block) {
                output.removeAll(keepingCapacity: true)
                input.withUnsafeBufferPointer { resampler.process($0, output: &output) }
            }
            return [fftResult, biquadResult, resamplerResult]
        }

        private static func measure(_ name: String, seconds: Double, sampleRate: Double, samplesPerIteration: Int, _ body: () -> Void) -> Measurement {
            let state = signposter.beginInterval("DSPBenchmark", "\(name)")
            defer { signposter.endInterval("DSPBenchmark", state) }
            let clock = ContinuousClock()
            let start = clock.now
            var iterations = 0
            var elapsed = 0.0
            repeat {
                for _ in 0..<8 { body() }
                iterations += 8
                let d = clock.now - start
                elapsed = Double(d.components.seconds) + Double(d.components.attoseconds) * 1e-18
            } while elapsed < seconds
            let sps = Double(iterations * samplesPerIteration) / max(elapsed, 1e-9)
            return Measurement(name: name, samplesPerSecond: sps, realtimeFactor: sps / sampleRate, iterations: iterations)
        }
    }

    /// Tools ▸ Benchmark (DSP): reports samples per second and × real time.
    static let dspBenchmarkDescriptor = EffectDescriptor(
        id: "sonique.dspBenchmark",
        name: "DSP Benchmark",
        category: .analyzer,
        kind: .analyzer,
        summary: "Measures FFT, filter and resampler throughput on this Mac.",
        params: [ParamSpec("testDuration", "Time per test", .number(min: 20, max: 5000, default: 300, unit: .milliseconds))],
        offline: { p in DSPBenchmarkAnalyzer(seconds: p.number("testDuration", 300) / 1000) })

    final class DSPBenchmarkAnalyzer: Analyzer {
        private let seconds: Double
        private var results: [DSPBenchmark.Measurement] = []

        init(seconds: Double) { self.seconds = seconds }

        override func finish(into output: inout AudioOutput) throws {
            results = DSPBenchmark.run(seconds: seconds, sampleRate: sampleRate)
            try super.finish(into: &output)
        }

        override func makeReport() -> AnalysisReport {
            if results.isEmpty { results = DSPBenchmark.run(seconds: seconds, sampleRate: sampleRate) }
            let lines = results.map {
                AnalysisReport.Line($0.name, String(format: "%.1f M samples/s (%.0f× real time at %.0f Hz)", $0.samplesPerSecond / 1e6, $0.realtimeFactor, sampleRate))
            }
            logger.info("DSP benchmark finished: \(lines.count, privacy: .public) tests")
            let text = lines.map { "\($0.label): \($0.value)" }.joined(separator: "\n") + "\n"
            return AnalysisReport(title: "DSP Benchmark", lines: lines, exportText: text)
        }
    }
}
