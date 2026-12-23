import Foundation

extension MeasureKit {
    /// Pitch reading of a selection (Tuner).
    public enum Tuner {
        public struct Reading: Sendable, Hashable {
            public var frequency: Double
            /// Nearest equal-tempered note, e.g. "A4".
            public var note: String
            /// Deviation from that note, −50…+50 cents.
            public var cents: Double
            /// 0…1 (1 − YIN aperiodicity), averaged over the windows used.
            public var confidence: Double
        }

        /// Note name and cents offset of `frequency` for tuning reference `a4` (Hz).
        public static func note(frequency: Double, reference a4: Double = 440) -> (name: String, cents: Double) {
            let midi = 69 + 12 * log2(frequency / a4)
            let nearest = midi.rounded()
            let idx = ((Int(nearest) % 12) + 12) % 12
            return ("\(Pitch.noteNames[idx])\(Int(nearest) / 12 - 1)", (midi - nearest) * 100)
        }

        /// Median of confident YIN estimates over ≤ 48 windows spread across `samples`.
        public static func estimate(samples: [Float], sampleRate: Double, reference: Double = 440, minHz: Double = 40, maxHz: Double = 2000) -> Reading? {
            let window = windowLength(sampleRate: sampleRate, minHz: minHz)
            guard samples.count >= window / 2 else { return nil }
            let hop = max(window, samples.count / 48)
            var estimates = [PitchDetector.Estimate]()
            samples.withUnsafeBufferPointer { buf in
                var start = 0
                repeat {
                    let n = min(window, buf.count - start)
                    if let e = PitchDetector.detect(UnsafeBufferPointer(rebasing: buf[start..<(start + n)]), sampleRate: sampleRate, minHz: minHz, maxHz: maxHz) {
                        estimates.append(e)
                    }
                    start += hop
                } while start + window <= buf.count
            }
            return reading(from: estimates, reference: reference)
        }

        static func windowLength(sampleRate: Double, minHz: Double) -> Int {
            max(RealFFT.nextPowerOfTwo(Int(3 * sampleRate / max(minHz, 1))), 2048)
        }

        static func reading(from estimates: [PitchDetector.Estimate], reference: Double) -> Reading? {
            let confident = estimates.filter { $0.confidence >= 0.7 }
            guard !confident.isEmpty else { return nil }
            let sorted = confident.map(\.frequency).sorted()
            let f = sorted[sorted.count / 2]
            let n = note(frequency: f, reference: reference)
            let conf = confident.map(\.confidence).reduce(0, +) / Double(confident.count)
            return Reading(frequency: f, note: n.name, cents: n.cents, confidence: conf)
        }
    }

    /// Analyze ▸ Tuner (Sonique): the pitch of the selection.
    static let tunerDescriptor = EffectDescriptor(
        id: "sonique.tuner",
        name: "Tuner",
        category: .analyzer,
        kind: .analyzer,
        summary: "Detects the pitch of the selection: frequency, note and cents.",
        params: [
            ParamSpec("reference", "A4 reference", .number(min: 400, max: 480, default: 440, unit: .hertz)),
            ParamSpec("minimum", "Lowest pitch", .number(min: 20, max: 1000, default: 40, unit: .hertz), advanced: true),
            ParamSpec("maximum", "Highest pitch", .number(min: 100, max: 5000, default: 2000, unit: .hertz), advanced: true),
        ],
        offline: { p in TunerAnalyzer(reference: p.number("reference", 440), minHz: p.number("minimum", 40), maxHz: max(p.number("maximum", 2000), p.number("minimum", 40) * 2)) })

    /// Streams the mono mix, estimating the pitch on up to 48 windows spread over the region.
    final class TunerAnalyzer: Analyzer {
        private let reference: Double, minHz: Double, maxHz: Double
        private var window = 4096
        private var hop = 4096
        private var buffer: [Float] = []
        private var skip = 0
        private var estimates: [PitchDetector.Estimate] = []

        init(reference: Double, minHz: Double, maxHz: Double) {
            self.reference = reference
            self.minHz = minHz
            self.maxHz = maxHz
        }

        override func start() throws {
            window = Tuner.windowLength(sampleRate: sampleRate, minHz: minHz)
            hop = max(window, Int(totalFrames) / 48)
            buffer = []
            buffer.reserveCapacity(window)
            skip = 0
            estimates = []
        }

        override func consume(_ chunk: AudioChunk) {
            let gain = 1 / Float(chunk.channels.count)
            var offset = 0
            while offset < chunk.frameCount {
                if skip > 0 {
                    let s = min(skip, chunk.frameCount - offset)
                    skip -= s
                    offset += s
                    continue
                }
                let m = min(window - buffer.count, chunk.frameCount - offset)
                let old = buffer.count
                buffer.append(contentsOf: repeatElement(0, count: m))
                buffer.withMutableBase { dst in
                    for ch in chunk.channels { VectorOps.mixAdd(ch.base + offset, into: dst + old, m, gain: gain) }
                }
                offset += m
                if buffer.count == window { detect() }
            }
        }

        private func detect() {
            if let e = PitchDetector.detect(buffer, sampleRate: sampleRate, minHz: minHz, maxHz: maxHz) { estimates.append(e) }
            buffer.removeAll(keepingCapacity: true)
            skip = hop - window
        }

        override func makeReport() -> AnalysisReport {
            if estimates.isEmpty && buffer.count >= window / 2 { detect() }
            guard let r = Tuner.reading(from: estimates, reference: reference) else {
                return AnalysisReport(title: "Tuner", lines: [.init("Result", "No clear pitch detected.")])
            }
            let lines: [AnalysisReport.Line] = [
                .init("Frequency", String(format: "%.2f Hz", r.frequency)),
                .init("Note", r.note),
                .init("Cents", String(format: "%+.1f ct", r.cents)),
                .init("Confidence", String(format: "%.0f %%", r.confidence * 100)),
            ]
            return AnalysisReport(title: "Tuner", lines: lines, exportText: lines.map { "\($0.label): \($0.value)" }.joined(separator: "\n") + "\n")
        }
    }

    /// Analyze ▸ Loudness Report (Sonique): EBU R128 / ITU-R BS.1770-4 measurements.
    static let loudnessReportDescriptor = EffectDescriptor(
        id: "sonique.loudnessReport",
        name: "Loudness Report",
        category: .analyzer,
        kind: .analyzer,
        summary: "Measures integrated loudness, loudness range, true peak and maximum momentary/short-term loudness.",
        params: [ParamSpec("dualMono", "Treat mono as dual-mono", .toggle(default: false), help: "Adds 3 dB to mono material, as EBU R128 s1 recommends.")],
        offline: { p in LoudnessReportAnalyzer(dualMono: p.bool("dualMono")) })

    final class LoudnessReportAnalyzer: Analyzer {
        private let dualMono: Bool
        private var meter: LoudnessMeter?
        private var stepFrames = 4800
        private var fill = 0
        private var steps = 0
        private var maxMomentary = -Double.infinity
        private var maxShortTerm = -Double.infinity
        private var momentaryHistory: [Double] = []

        init(dualMono: Bool) { self.dualMono = dualMono }

        override func start() throws {
            meter = LoudnessMeter(sampleRate: sampleRate, channelCount: channelCount, dualMono: dualMono,
                                  historyHours: Double(totalFrames) / sampleRate / 3600 + 0.01)
            stepFrames = max(Int(sampleRate / 10), 1)
            fill = 0
            steps = 0
            maxMomentary = -.infinity
            maxShortTerm = -.infinity
            momentaryHistory = []
        }

        override func consume(_ chunk: AudioChunk) {
            guard let meter else { return }
            var offset = 0
            while offset < chunk.frameCount {
                let n = min(stepFrames - fill, chunk.frameCount - offset)
                meter.process(chunk.channels.map { $0.base + offset }, frameCount: n)
                fill += n
                offset += n
                if fill == stepFrames {
                    fill = 0
                    steps += 1
                    let m = meter.momentary
                    maxMomentary = max(maxMomentary, m)
                    momentaryHistory.append(m)
                    if steps >= 30 { maxShortTerm = max(maxShortTerm, meter.shortTerm) }
                }
            }
        }

        override func makeReport() -> AnalysisReport {
            guard let meter else { return AnalysisReport(title: "") }
            if steps < 30 { maxShortTerm = meter.shortTerm }
            let integrated = meter.integrated
            let lines: [AnalysisReport.Line] = [
                .init("Integrated loudness", formatDB(integrated, decimals: 1, unit: "LUFS")),
                .init("Loudness range", String(format: "%.1f LU", meter.loudnessRange)),
                .init("True peak", formatDB(meter.truePeakDB, decimals: 1, unit: "dBTP")),
                .init("Sample peak", formatDB(Double(Decibels.fromLinear(meter.samplePeak)), decimals: 1, unit: "dBFS")),
                .init("Max momentary", formatDB(maxMomentary, decimals: 1, unit: "LUFS")),
                .init("Max short-term", formatDB(maxShortTerm, decimals: 1, unit: "LUFS")),
            ]
            let stride = max(momentaryHistory.count / 1500, 1)
            let points = Swift.stride(from: 0, to: momentaryHistory.count, by: stride).map {
                CurvePoint(x: Double($0 + 1) / 10, y: max(momentaryHistory[$0], -70))
            }
            let plot = ResponseCurve(kind: .timeDomain, points: points, xRange: 0...max(duration, 0.1), yRange: -70...0,
                                     xLabel: "Time (s)", yLabel: "Momentary loudness (LUFS)")
            let text = lines.map { "\($0.label): \($0.value)" }.joined(separator: "\n") + "\n"
            return AnalysisReport(title: "Loudness Report", lines: lines, plot: plot, passed: nil, exportText: text)
        }

        /// Integrated loudness, available after the report was built (for tests and scripting).
        var integratedLoudness: Double { meter?.integrated ?? -.infinity }
    }
}
