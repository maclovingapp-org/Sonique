import Foundation

extension MeasureKit {
    /// Contrast analysis (Audacity 3.7 Analyze ▸ Contrast) against WCAG 2 success criterion
    /// 1.4.7 "Low or No Background Audio": foreground speech must be at least 20 dB louder
    /// than the background.
    public enum Contrast {
        /// Minimum foreground − background RMS difference that passes (dB).
        public static let wcagThresholdDB = 20.0

        /// RMS level (dBFS) of all channels taken together; −∞ for silence or no audio.
        public static func rmsDB(_ channels: [[Float]]) -> Double {
            var sum = 0.0
            var count = 0
            for ch in channels where !ch.isEmpty {
                sum += Double(VectorOps.sumOfSquares(ch, ch.count))
                count += ch.count
            }
            guard count > 0 else { return -.infinity }
            return Decibels.fromPower(sum / Double(count))
        }

        /// Measures foreground and background RMS and the WCAG verdict (difference ≥ 20 dB).
        /// `sampleRate` documents the material's rate; RMS itself is rate-independent.
        public static func measure(foreground: [[Float]], background: [[Float]], sampleRate: Double) -> (foregroundRMSdB: Double, backgroundRMSdB: Double, differenceDB: Double, passesWCAG: Bool) {
            let fg = rmsDB(foreground)
            let bg = rmsDB(background)
            let diff: Double
            if fg.isFinite && bg.isFinite {
                diff = fg - bg
            } else if fg.isFinite {
                diff = .infinity
            } else {
                diff = bg.isFinite ? -.infinity : 0
            }
            return (fg, bg, diff, diff >= wcagThresholdDB)
        }
    }

    /// Analyze ▸ Contrast: reports the RMS of one selection; the Contrast sheet measures the
    /// foreground and background selections separately and compares them with `Contrast.measure`.
    static let contrastDescriptor = EffectDescriptor(
        id: "sonique.contrast",
        name: "Contrast",
        category: .analyzer,
        kind: .analyzer,
        summary: "Measures the RMS level of a foreground or background selection (WCAG 2 1.4.7).",
        params: [ParamSpec("role", "Selection", .choice(options: ["Foreground", "Background"], default: 0))],
        offline: { p in RMSAnalyzer(mode: .contrast(background: p.int("role") == 1)) })

    /// Analyze ▸ Measure RMS: per-channel and combined RMS in dB.
    static let measureRMSDescriptor = EffectDescriptor(
        id: "sonique.measureRMS",
        name: "Measure RMS",
        category: .analyzer,
        kind: .analyzer,
        summary: "Measures the RMS level of each channel and of all channels combined.",
        params: [],
        offline: { _ in RMSAnalyzer(mode: .measure) })

    final class RMSAnalyzer: Analyzer {
        enum Mode {
            case measure
            case contrast(background: Bool)
        }

        private let mode: Mode
        private var sums: [Double] = []

        init(mode: Mode) { self.mode = mode }

        override func start() throws { sums = Array(repeating: 0, count: channelCount) }

        override func consume(_ chunk: AudioChunk) {
            for c in 0..<min(sums.count, chunk.channels.count) {
                sums[c] += Double(VectorOps.sumOfSquares(chunk.channels[c].base, chunk.frameCount))
            }
        }

        /// RMS (dB) of channel `c`, or of all channels when nil.
        func rmsDB(channel c: Int?) -> Double {
            guard framesAnalyzed > 0 else { return -.infinity }
            if let c { return Decibels.fromPower(sums[c] / Double(framesAnalyzed)) }
            return Decibels.fromPower(sums.reduce(0, +) / Double(framesAnalyzed * Int64(max(sums.count, 1))))
        }

        override func makeReport() -> AnalysisReport {
            let combined = rmsDB(channel: nil)
            switch mode {
            case let .contrast(background):
                let role = background ? "Background" : "Foreground"
                var lines = [AnalysisReport.Line("\(role) RMS", formatDB(combined, unit: "dB")),
                             AnalysisReport.Line("Duration", formatSeconds(duration))]
                if !combined.isFinite { lines.append(.init("Note", "The selection is silent.")) }
                return AnalysisReport(title: "Contrast: \(role)", lines: lines,
                                      exportText: "\(role) RMS: \(formatDB(combined))\n")
            case .measure:
                var lines = [AnalysisReport.Line]()
                if sums.count == 1 {
                    lines.append(.init("Mono", formatDB(combined)))
                } else {
                    for c in sums.indices {
                        let name = sums.count == 2 ? (c == 0 ? "Left" : "Right") : "Channel \(c + 1)"
                        lines.append(.init(name, formatDB(rmsDB(channel: c))))
                    }
                    lines.append(.init(sums.count == 2 ? "Stereo" : "Combined", formatDB(combined)))
                }
                let text = lines.map { "\($0.label): \($0.value)" }.joined(separator: "\n") + "\n"
                return AnalysisReport(title: "Measure RMS", lines: lines, exportText: text)
            }
        }
    }

    /// Analyze ▸ Find Clipping (Audacity 3.7).
    static let findClippingDescriptor = EffectDescriptor(
        id: "sonique.findClipping",
        name: "Find Clipping",
        category: .analyzer,
        kind: .analyzer,
        summary: "Marks runs of clipped (full-scale) samples.",
        params: [
            ParamSpec("start", "Start threshold", .integer(min: 1, max: 10_000, default: 3, unit: .samples),
                      help: "Consecutive clipped samples needed to report a clip."),
            ParamSpec("stop", "Stop threshold", .integer(min: 1, max: 10_000, default: 3, unit: .samples),
                      help: "Unclipped samples needed to end a clipped run."),
        ],
        offline: { p in FindClippingAnalyzer(start: max(p.int("start", 3), 1), stop: max(p.int("stop", 3), 1)) })

    final class FindClippingAnalyzer: Analyzer {
        /// Samples at or beyond ±(1 − 1/32768) count as clipped (the 16-bit full-scale value).
        static let clipLevel: Float = 1 - 1 / 32_768

        private struct RunState {
            var runStart: Int64 = -1
            var lastClipped: Int64 = -1
            var clippedCount = 0
            var quiet = 0
        }

        private let startThreshold: Int
        private let stopThreshold: Int
        private var states: [RunState] = []
        private var regions: [(Int64, Int64)] = []

        init(start: Int, stop: Int) {
            startThreshold = start
            stopThreshold = stop
        }

        override func start() throws {
            states = Array(repeating: RunState(), count: channelCount)
            regions = []
        }

        override func consume(_ chunk: AudioChunk) {
            let level = FindClippingAnalyzer.clipLevel
            for c in 0..<min(states.count, chunk.channels.count) {
                let p = chunk.channels[c].base
                var s = states[c]
                for i in 0..<chunk.frameCount {
                    let frame = chunk.startFrame + Int64(i)
                    if abs(p[i]) >= level {
                        if s.runStart < 0 { s.runStart = frame }
                        s.clippedCount += 1
                        s.lastClipped = frame
                        s.quiet = 0
                    } else if s.runStart >= 0 {
                        s.quiet += 1
                        if s.quiet >= stopThreshold { close(&s) }
                    }
                }
                states[c] = s
            }
        }

        private func close(_ s: inout RunState) {
            if s.clippedCount >= startThreshold { regions.append((s.runStart, s.lastClipped + 1)) }
            s = RunState()
        }

        override func makeReport() -> AnalysisReport {
            for c in states.indices where states[c].runStart >= 0 { close(&states[c]) }
            // Merge overlapping runs found on different channels.
            var merged = [(Int64, Int64)]()
            for r in regions.sorted(by: { $0.0 < $1.0 }) {
                if let last = merged.last, r.0 <= last.1 {
                    merged[merged.count - 1].1 = max(last.1, r.1)
                } else {
                    merged.append(r)
                }
            }
            let labels = merged.map { AnalysisLabel(start: Double($0.0) / sampleRate, end: Double($0.1) / sampleRate, text: "Clipped") }
            let summary = labels.isEmpty ? "No clipping found." : "\(labels.count) clipped region\(labels.count == 1 ? "" : "s") found."
            return AnalysisReport(title: "Find Clipping", lines: [.init("Result", summary)], labels: labels)
        }
    }
}
