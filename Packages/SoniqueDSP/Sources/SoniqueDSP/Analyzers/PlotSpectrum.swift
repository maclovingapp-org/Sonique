import Foundation

extension MeasureKit.SpectrumAnalyzer {
    /// Locates the peak of `values`: the loudest bin above DC for spectra, and for lag
    /// algorithms the highest point after the initial lag-0 lobe has fallen to its first minimum.
    /// Returns a fractional index refined by parabolic interpolation.
    static func findPeak(_ values: [Float], algorithm: MeasureKit.SpectrumAlgorithm) -> (index: Double, value: Double) {
        let half = values.count
        guard half > 3 else { return (0, Double(values.first ?? 0)) }
        var lo = 1
        var hi = half
        if algorithm.isLagDomain {
            while lo < half - 2 && values[lo + 1] <= values[lo] { lo += 1 }
            if algorithm == .cepstrum { hi = max(half - 4, lo + 1) }
        }
        var best = lo
        for i in lo..<hi where values[i] > values[best] { best = i }
        var index = Double(best)
        var value = Double(values[best])
        if best > 0 && best < half - 1 {
            let a = Double(values[best - 1]), b = Double(values[best]), c = Double(values[best + 1])
            let denom = a - 2 * b + c
            if abs(denom) > 1e-12 {
                let delta = min(max(0.5 * (a - c) / denom, -0.5), 0.5)
                index += delta
                value = b - 0.25 * (a - c) * delta
            }
        }
        return (index, value)
    }

    static func makeResult(values: [Float], accumulator acc: Accumulator, logFrequency: Bool) -> MeasureKit.SpectrumResult {
        let sr = acc.sampleRate
        let n = Double(acc.size)
        let lag = acc.algorithm.isLagDomain
        let (peakIndex, peakValue) = findPeak(values, algorithm: acc.algorithm)
        let peakX = lag ? peakIndex / sr : peakIndex * sr / n
        let peakFrequency = lag ? (peakIndex > 0 ? sr / peakIndex : 0) : peakX
        let firstPoint = (!lag && logFrequency) ? 1 : 0
        var points = [CurvePoint]()
        points.reserveCapacity(values.count)
        for i in firstPoint..<values.count {
            points.append(CurvePoint(x: lag ? Double(i) / sr : Double(i) * sr / n, y: Double(values[i])))
        }
        var text = lag ? "Lag (seconds)\tFrequency (Hz)\tLevel\n" : "Frequency (Hz)\tLevel (dB)\n"
        text.reserveCapacity(values.count * 32)
        for i in 1..<max(values.count, 1) {
            if lag {
                text += String(format: "%f\t%f\t%f\n", Double(i) / sr, sr / Double(i), Double(values[i]))
            } else {
                text += String(format: "%f\t%f\n", Double(i) * sr / n, Double(values[i]))
            }
        }
        return MeasureKit.SpectrumResult(
            algorithm: acc.algorithm, sampleRate: sr, size: acc.size, window: acc.window, logFrequency: logFrequency,
            values: values, points: points, peakX: peakX, peakValue: peakValue, peakFrequency: peakFrequency,
            peakNote: Pitch.name(frequency: peakFrequency), windowCount: acc.windowCount, exportText: text)
    }
}

extension MeasureKit {
    /// Analyze ▸ Plot Spectrum (Audacity 3.7).
    static let plotSpectrumDescriptor = EffectDescriptor(
        id: "sonique.plotSpectrum",
        name: "Plot Spectrum",
        category: .analyzer,
        kind: .analyzer,
        summary: "Plots the averaged frequency spectrum (or autocorrelation / cepstrum) of the selection.",
        params: [
            ParamSpec("algorithm", "Algorithm", .choice(options: SpectrumAlgorithm.names, default: 0)),
            ParamSpec("window", "Function", .choice(options: WindowFunction.allCases.map(\.rawValue), default: 3)),
            ParamSpec("size", "Size", .choice(options: SpectrumAnalyzer.sizes.map { String($0) }, default: 3)),
            ParamSpec("axis", "Axis", .choice(options: ["Linear frequency", "Log frequency"], default: 1)),
        ],
        offline: { p in
            let sizes = SpectrumAnalyzer.sizes
            let windows = WindowFunction.allCases
            return PlotSpectrumAnalyzer(
                size: sizes[min(max(p.int("size", 3), 0), sizes.count - 1)],
                window: windows[min(max(p.int("window", 3), 0), windows.count - 1)],
                algorithm: SpectrumAlgorithm(rawValue: p.int("algorithm")) ?? .spectrum,
                logFrequency: p.int("axis", 1) == 1)
        })

    final class PlotSpectrumAnalyzer: Analyzer {
        private let size: Int
        private let window: WindowFunction
        private let algorithm: SpectrumAlgorithm
        private let logFrequency: Bool
        private var accumulator: SpectrumAnalyzer.Accumulator?

        init(size: Int, window: WindowFunction, algorithm: SpectrumAlgorithm, logFrequency: Bool) {
            self.size = size
            self.window = window
            self.algorithm = algorithm
            self.logFrequency = logFrequency
        }

        override func start() throws {
            accumulator = SpectrumAnalyzer.Accumulator(sampleRate: sampleRate, size: size, window: window, algorithm: algorithm)
        }

        override func consume(_ chunk: AudioChunk) {
            accumulator?.add(chunk.channels.map { UnsafeBufferPointer(rebasing: $0[0..<min(chunk.frameCount, $0.count)]) })
        }

        override func makeReport() -> AnalysisReport {
            guard let acc = accumulator, framesAnalyzed > 0 else {
                return AnalysisReport(title: "Plot Spectrum", lines: [.init("Result", "No audio selected.")])
            }
            let state = signposter.beginInterval("PlotSpectrum")
            defer { signposter.endInterval("PlotSpectrum", state) }
            let r = acc.result(logFrequency: logFrequency)
            var lines = [AnalysisReport.Line]()
            if algorithm == .spectrum {
                lines.append(.init("Peak", String(format: "%.1f Hz (%@) = %.2f dB", r.peakFrequency, r.peakNote, r.peakValue)))
            } else {
                lines.append(.init("Peak", String(format: "%.6f s (%.1f Hz) (%@) = %.4f", r.peakX, r.peakFrequency, r.peakNote, r.peakValue)))
            }
            lines.append(.init("Windows averaged", "\(r.windowCount) × \(r.size) (\(r.window.rawValue))"))
            if acc.samplesConsumed >= SpectrumAnalyzer.maximumSamples {
                lines.append(.init("Note", String(format: "Only the first %.1f seconds were analyzed.", Double(SpectrumAnalyzer.maximumSamples) / sampleRate)))
            }
            return AnalysisReport(title: "Frequency Analysis", lines: lines, plot: r.curve, exportText: r.exportText)
        }
    }
}
