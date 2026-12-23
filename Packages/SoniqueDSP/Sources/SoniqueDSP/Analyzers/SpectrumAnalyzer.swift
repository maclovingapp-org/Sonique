import Accelerate
import Foundation

extension MeasureKit {
    /// Plot Spectrum algorithms (Audacity 3.7's "Algorithm" menu).
    public enum SpectrumAlgorithm: Int, CaseIterable, Sendable, Hashable {
        case spectrum, autocorrelation, cubeRootAutocorrelation, enhancedAutocorrelation, cepstrum

        public static let names = ["Spectrum", "Standard Autocorrelation", "Cuberoot Autocorrelation", "Enhanced Autocorrelation", "Cepstrum"]

        /// Whether the x axis is lag (seconds) rather than frequency.
        public var isLagDomain: Bool { self != .spectrum }
    }

    /// The output of `SpectrumAnalyzer.compute`.
    public struct SpectrumResult: Sendable, Hashable {
        public var algorithm: SpectrumAlgorithm
        public var sampleRate: Double
        public var size: Int
        public var window: WindowFunction
        public var logFrequency: Bool
        /// One value per bin/lag `i` in `0..<size/2`: dB for `.spectrum`, raw correlation or
        /// cepstral values otherwise.
        public var values: [Float]
        /// Plot points: x = Hz (spectrum) or lag seconds (other algorithms).
        public var points: [CurvePoint]
        /// Peak position on the x axis (Hz or seconds) and its value.
        public var peakX: Double
        public var peakValue: Double
        /// Peak expressed as a frequency (for lag algorithms, 1 / lag).
        public var peakFrequency: Double
        /// "A4 +3 ct" style name of `peakFrequency`.
        public var peakNote: String
        /// Number of (50 %-overlapping) windows averaged.
        public var windowCount: Int
        /// Tab-separated export matching Audacity's spectrum.txt.
        public var exportText: String

        /// A plot for the report sheet.
        public var curve: ResponseCurve {
            let xs = points.map(\.x), ys = points.map(\.y)
            let xLo = xs.min() ?? 0, xHi = max(xs.max() ?? 1, xLo + 1e-9)
            var yHi = ys.max() ?? 0, yLo = ys.min() ?? -1
            if algorithm == .spectrum {
                yHi = (yHi / 10).rounded(.up) * 10
                yLo = max(yLo, yHi - 120)
            }
            if yHi <= yLo { yHi = yLo + 1 }
            return ResponseCurve(kind: algorithm == .spectrum ? .frequencyResponse : .timeDomain, points: points,
                                 logX: logFrequency && algorithm == .spectrum, xRange: xLo...xHi, yRange: yLo...yHi,
                                 xLabel: algorithm == .spectrum ? "Frequency (Hz)" : "Lag (seconds)",
                                 yLabel: algorithm == .spectrum ? "Level (dB)" : "Level")
        }
    }

    /// Averaged-periodogram spectrum analysis exactly like Audacity's Plot Spectrum:
    /// 50 %-overlapping windows over the whole selection, multichannel audio mixed to mono.
    public enum SpectrumAnalyzer {
        /// Window sizes Plot Spectrum offers.
        public static let sizes = (7...16).map { 1 << $0 }
        /// Audacity analyzes at most this many samples (about 237 s at 44.1 kHz).
        public static let maximumSamples = 10_485_760

        /// Analyzes a mono signal. `size` is rounded to a power of two in 128…65536.
        public static func compute(samples: [Float], sampleRate: Double, size: Int, window: WindowFunction, algorithm: SpectrumAlgorithm, logFrequency: Bool) -> SpectrumResult {
            let acc = Accumulator(sampleRate: sampleRate, size: size, window: window, algorithm: algorithm)
            samples.withUnsafeBufferPointer { acc.add([$0]) }
            return acc.result(logFrequency: logFrequency)
        }

        /// Analyzes several channels, averaged (mixed down) sample by sample as Audacity does.
        public static func compute(channels: [[Float]], sampleRate: Double, size: Int, window: WindowFunction, algorithm: SpectrumAlgorithm, logFrequency: Bool) -> SpectrumResult {
            let length = channels.map(\.count).min() ?? 0
            var mono = [Float](repeating: 0, count: length)
            let gain = 1 / Float(max(channels.count, 1))
            mono.withMutableBase { dst in
                for ch in channels { ch.withBase { VectorOps.mixAdd($0, into: dst, length, gain: gain) } }
            }
            return compute(samples: mono, sampleRate: sampleRate, size: size, window: window, algorithm: algorithm, logFrequency: logFrequency)
        }

        /// Rounds to the nearest supported window size.
        public static func validSize(_ size: Int) -> Int {
            sizes.min { abs($0 - size) < abs($1 - size) } ?? 1024
        }

        /// Streaming accumulator: feed audio in any chunk sizes, then read `result`.
        public final class Accumulator {
            public let sampleRate: Double
            public let size: Int
            public let window: WindowFunction
            public let algorithm: SpectrumAlgorithm
            private let fft: RealFFT
            private let windowSamples: [Float]
            private var pending: [Float] = []
            private var sums: [Double]
            private var re: [Float], im: [Float], buf: [Float], power: [Float]
            public private(set) var windowCount = 0
            public private(set) var samplesConsumed = 0

            public init(sampleRate: Double, size: Int, window: WindowFunction, algorithm: SpectrumAlgorithm) {
                self.sampleRate = sampleRate
                self.size = SpectrumAnalyzer.validSize(size)
                self.window = window
                self.algorithm = algorithm
                fft = RealFFT(size: self.size)
                windowSamples = window.make(size: self.size)
                sums = Array(repeating: 0, count: self.size / 2)
                re = Array(repeating: 0, count: self.size / 2 + 1)
                im = re
                buf = Array(repeating: 0, count: self.size)
                power = buf
                pending.reserveCapacity(self.size * 2)
            }

            /// Adds planar audio (channels are averaged). Input beyond `maximumSamples` is ignored.
            public func add(_ channels: [UnsafeBufferPointer<Float>]) {
                guard let first = channels.first else { return }
                let n = min(first.count, SpectrumAnalyzer.maximumSamples - samplesConsumed)
                guard n > 0 else { return }
                let scale = 1 / Float(channels.count)
                var offset = 0
                while offset < n {
                    let m = min(n - offset, size)
                    let old = pending.count
                    pending.append(contentsOf: repeatElement(0, count: m))
                    pending.withUnsafeMutableBufferPointer { dst in
                        let d = dst.base + old
                        for ch in channels { VectorOps.mixAdd(ch.base + offset, into: d, max(min(m, ch.count - offset), 0), gain: scale) }
                    }
                    offset += m
                    while pending.count >= size {
                        processWindow()
                        pending.removeFirst(size / 2)
                    }
                }
                samplesConsumed += n
            }

            private func processWindow() {
                let half = size / 2
                pending.withBase { src in buf.withMutableBase { vDSP_vmul(src, 1, windowSamples, 1, $0, 1, vDSP_Length(size)) } }
                buf.withBase { fft.forward($0, real: &re, imag: &im) }
                // |X[k]|² for k in 0...half, mirrored to a full symmetric N-point array.
                for k in 0...half { power[k] = re[k] * re[k] + im[k] * im[k] }
                for k in 1..<half { power[size - k] = power[k] }
                switch algorithm {
                case .spectrum:
                    for k in 0..<half { sums[k] += Double(power[k]) }
                case .autocorrelation, .cubeRootAutocorrelation, .enhancedAutocorrelation:
                    if algorithm == .autocorrelation {
                        var n = Int32(size)
                        power.withMutableBase { vvsqrtf($0, $0, &n) }
                    } else {
                        var n = Int32(size)
                        power.withMutableBase { vvcbrtf($0, $0, &n) }
                    }
                    power.withBase { fft.forward($0, real: &re, imag: &im) }
                    for k in 0..<half { sums[k] += Double(re[k]) }
                case .cepstrum:
                    let minPower = 1e-20 * Float(size) * Float(size)
                    for k in 0...half { re[k] = logf(max(power[k], minPower)) }
                    for k in 0...half { im[k] = 0 }
                    fft.inverse(real: re, imag: im, output: &buf)
                    for k in 0..<half { sums[k] += Double(buf[k]) }
                }
                windowCount += 1
            }

            /// Final averaged values, peak and export text.
            public func result(logFrequency: Bool) -> SpectrumResult {
                // A selection shorter than one window is zero-padded to a single window.
                if windowCount == 0 && !pending.isEmpty {
                    pending.append(contentsOf: repeatElement(0, count: size - pending.count))
                    processWindow()
                    pending.removeAll()
                }
                let values = finalValues()
                return SpectrumAnalyzer.makeResult(values: values, accumulator: self, logFrequency: logFrequency)
            }

            private func finalValues() -> [Float] {
                let half = size / 2
                let windows = Double(max(windowCount, 1))
                var out = [Float](repeating: 0, count: half)
                switch algorithm {
                case .spectrum:
                    let wsum = windowSamples.reduce(0) { $0 + Double($1) }
                    let wss = wsum > 0 ? 4 / (wsum * wsum) : 1
                    for k in 0..<half { out[k] = Float(10 * log10(max(sums[k] * wss / windows, 1e-30))) }
                case .autocorrelation, .cubeRootAutocorrelation, .cepstrum:
                    for k in 0..<half { out[k] = Float(sums[k] / windows) }
                case .enhancedAutocorrelation:
                    // Peak pruning (Tolonen & Karjalainen 2000): clip, subtract the time-doubled
                    // curve, clip again.
                    for k in 0..<half { out[k] = max(Float(sums[k] / windows), 0) }
                    let clipped = out
                    for k in 0..<half {
                        if k % 2 == 0 {
                            out[k] -= clipped[k / 2]
                        } else {
                            out[k] -= (clipped[k / 2] + clipped[min(k / 2 + 1, half - 1)]) / 2
                        }
                    }
                    for k in 0..<half { out[k] = max(out[k], 0) }
                }
                return out
            }
        }
    }
}
