import Foundation

extension MeasureKit {
    /// Analyze ▸ Label Sounds (Audacity 3.7 label-sounds.ny).
    static let labelSoundsDescriptor = EffectDescriptor(
        id: "sonique.labelSounds",
        name: "Mark Sounds",
        category: .analyzer,
        kind: .analyzer,
        summary: "Marks sounds separated by silence, as points or ranges.",
        params: [
            ParamSpec("threshold", "Threshold level", .number(min: -100, max: 0, default: -30, unit: .decibels)),
            ParamSpec("measurement", "Threshold measurement", .choice(options: ["Peak level", "Average level", "RMS level"], default: 0)),
            ParamSpec("minimumSilence", "Minimum silence duration", .number(min: 0.01, max: 3600, default: 1, unit: .seconds)),
            ParamSpec("minimumInterval", "Minimum label interval", .number(min: 0.01, max: 7200, default: 1, unit: .seconds),
                      help: "Sounds starting closer than this to the previous label are merged into it."),
            ParamSpec("labelType", "Label type", .choice(options: ["Point before sound", "Point after sound", "Region around sounds", "Region between sounds"], default: 2)),
            ParamSpec("maximumLeading", "Maximum leading silence", .number(min: 0, max: 3600, default: 0, unit: .seconds)),
            ParamSpec("maximumTrailing", "Maximum trailing silence", .number(min: 0, max: 3600, default: 0, unit: .seconds)),
            ParamSpec("text", "Label text", .text(default: "Sound ##1"),
                      help: "## is replaced by the label number; ##1 or ##01 set the first number and padding."),
        ],
        offline: { p in
            let measure: LevelEnvelope.Measure = switch p.int("measurement") {
            case 1: .average
            case 2: .rms
            default: .peak
            }
            return LabelSoundsAnalyzer(
                threshold: p.number("threshold", -30), measure: measure, minimumSilence: p.number("minimumSilence", 1),
                minimumInterval: p.number("minimumInterval", 1), labelType: p.int("labelType", 2),
                leading: p.number("maximumLeading", 0), trailing: p.number("maximumTrailing", 0), text: p.text("text", "Sound ##1"))
        })

    final class LabelSoundsAnalyzer: Analyzer {
        private let threshold: Float
        private let measure: LevelEnvelope.Measure
        private let minimumSilence: Double
        private let minimumInterval: Double
        private let labelType: Int
        private let leading: Double
        private let trailing: Double
        private let text: String
        private var envelope: LevelEnvelope?

        init(threshold: Double, measure: LevelEnvelope.Measure, minimumSilence: Double, minimumInterval: Double, labelType: Int, leading: Double, trailing: Double, text: String) {
            self.threshold = Float(Decibels.toLinear(threshold))
            self.measure = measure
            self.minimumSilence = minimumSilence
            self.minimumInterval = minimumInterval
            self.labelType = labelType
            self.leading = max(leading, 0)
            self.trailing = max(trailing, 0)
            self.text = text
        }

        override func start() throws {
            envelope = LevelEnvelope(hop: max(Int(sampleRate / 100), 1), measure: measure, combine: .max)
        }

        override func consume(_ chunk: AudioChunk) { envelope?.add(chunk) }

        override func makeReport() -> AnalysisReport {
            guard let env = envelope else { return AnalysisReport(title: "") }
            env.finish()
            let frame = env.frameDuration(sampleRate: sampleRate)
            let total = duration
            let runs = soundRuns(env.values, threshold: threshold, minGap: max(Int((minimumSilence / frame).rounded()), 1))
            // Merge sounds that start within the minimum label interval of the current one.
            var sounds = [(start: Double, end: Double)]()
            for r in runs {
                let s = Double(r.lowerBound) * frame, e = min(Double(r.upperBound) * frame, total)
                if let last = sounds.last, s - last.start < minimumInterval {
                    sounds[sounds.count - 1].end = e
                } else {
                    sounds.append((s, e))
                }
            }
            // Leading/trailing silence may not cross into the neighbouring sound.
            var lead = [Double](repeating: 0, count: sounds.count)
            var trail = lead
            for i in sounds.indices {
                let gapAfter = i + 1 < sounds.count ? sounds[i + 1].start - sounds[i].end : total - sounds[i].end
                trail[i] = min(trailing, max(gapAfter, 0))
                let gapBefore = i > 0 ? sounds[i].start - sounds[i - 1].end - trail[i - 1] : sounds[i].start
                lead[i] = min(leading, max(gapBefore, 0))
            }
            var labels = [AnalysisLabel]()
            switch labelType {
            case 0:
                for (i, s) in sounds.enumerated() {
                    let t = s.start - lead[i]
                    labels.append(AnalysisLabel(start: t, end: t, text: numberedLabel(text, index: i)))
                }
            case 1:
                for (i, s) in sounds.enumerated() {
                    let t = s.end + trail[i]
                    labels.append(AnalysisLabel(start: t, end: t, text: numberedLabel(text, index: i)))
                }
            case 3:
                for i in sounds.indices.dropLast() {
                    labels.append(AnalysisLabel(start: sounds[i].end + trail[i], end: sounds[i + 1].start - lead[i + 1],
                                                text: numberedLabel(text, index: i)))
                }
            default:
                for (i, s) in sounds.enumerated() {
                    labels.append(AnalysisLabel(start: s.start - lead[i], end: s.end + trail[i], text: numberedLabel(text, index: i)))
                }
            }
            let summary = sounds.isEmpty ? "No sounds found. Try lowering the threshold or reducing the minimum silence duration." : "\(sounds.count) sound\(sounds.count == 1 ? "" : "s") found."
            return AnalysisReport(title: "Mark Sounds", lines: [.init("Result", summary), .init("Labels", "\(labels.count)")], labels: labels)
        }
    }

    /// Tools ▸ Regular Interval Labels (Audacity 3.7). Uses only the selection length.
    static let regularIntervalLabelsDescriptor = EffectDescriptor(
        id: "sonique.regularIntervalLabels",
        name: "Regular Interval Markers",
        category: .analyzer,
        kind: .analyzer,
        summary: "Places markers at regular intervals across the selection.",
        params: [
            ParamSpec("mode", "Create labels based on", .choice(options: ["Number and Interval", "Number of Labels", "Label Interval"], default: 0)),
            ParamSpec("number", "Number of labels", .integer(min: 1, max: 1000, default: 10)),
            ParamSpec("interval", "Label interval", .number(min: 0.001, max: 3600, default: 10, unit: .seconds)),
            ParamSpec("region", "Length of label region", .number(min: 0, max: 3600, default: 0, unit: .seconds)),
            ParamSpec("adjust", "Adjust label interval to fit length", .toggle(default: false)),
            ParamSpec("text", "Label text", .text(default: "Label")),
            ParamSpec("digits", "Minimum number of digits in label", .choice(options: [
                "None - Text Only", "1 (Before Label)", "2 (Before Label)", "3 (Before Label)",
                "1 (After Label)", "2 (After Label)", "3 (After Label)",
            ], default: 2)),
            ParamSpec("firstNumber", "Begin numbering from", .integer(min: 0, max: 1_000_000, default: 1)),
        ],
        offline: { p in
            RegularIntervalLabelsAnalyzer(settings: .init(
                mode: p.int("mode"), number: max(p.int("number", 10), 1), interval: max(p.number("interval", 10), 0.001),
                region: max(p.number("region", 0), 0), adjust: p.bool("adjust"), text: p.text("text", "Label"),
                digits: p.int("digits", 2), firstNumber: p.int("firstNumber", 1)))
        })

    /// Settings and label placement of Regular Interval Labels.
    public struct RegularIntervalSettings: Sendable, Hashable {
        /// 0 = number and interval, 1 = number of labels, 2 = label interval.
        public var mode: Int
        public var number: Int
        public var interval: Double
        public var region: Double
        public var adjust: Bool
        public var text: String
        /// Index into the "Minimum number of digits" menu (0 = text only, 1–3 before, 4–6 after).
        public var digits: Int
        public var firstNumber: Int

        public init(mode: Int, number: Int, interval: Double, region: Double, adjust: Bool, text: String, digits: Int, firstNumber: Int) {
            self.mode = mode
            self.number = number
            self.interval = interval
            self.region = region
            self.adjust = adjust
            self.text = text
            self.digits = digits
            self.firstNumber = firstNumber
        }

        /// Labels for a selection of `length` seconds.
        ///
        /// - Number and Interval: `number` labels `interval` apart (may extend past the selection).
        /// - Number of Labels: `number` labels spread over the selection (`adjust` puts the last
        ///   one exactly at the end).
        /// - Label Interval: labels every `interval` seconds while inside the selection (`adjust`
        ///   stretches the interval so the last label lands exactly on the end).
        public func labels(length: Double) -> [AnalysisLabel] {
            var count = number
            var step = interval
            switch mode {
            case 1:
                step = adjust && number > 1 ? length / Double(number - 1) : length / Double(number)
            case 2:
                if adjust {
                    let slots = max(Int((length / interval).rounded()), 1)
                    step = length / Double(slots)
                    count = slots + 1
                } else {
                    count = Int((length / interval + 1e-9).rounded(.down)) + 1
                }
            default: break
            }
            return (0..<max(count, 0)).map { i in
                let t = Double(i) * step
                return AnalysisLabel(start: t, end: t + region, text: labelText(i))
            }
        }

        func labelText(_ i: Int) -> String {
            guard digits > 0 else { return text }
            let width = (digits - 1) % 3 + 1
            let n = String(firstNumber + i)
            let padded = String(repeating: "0", count: max(width - n.count, 0)) + n
            return digits <= 3 ? padded + text : text + padded
        }
    }

    final class RegularIntervalLabelsAnalyzer: Analyzer {
        private let settings: RegularIntervalSettings
        init(settings: RegularIntervalSettings) { self.settings = settings }

        override func makeReport() -> AnalysisReport {
            let length = Double(totalFrames) / sampleRate
            let labels = settings.labels(length: length)
            var lines = [AnalysisReport.Line("Labels", "\(labels.count)")]
            if labels.count > 1 { lines.append(.init("Interval", formatSeconds(labels[1].start - labels[0].start))) }
            if let last = labels.last, last.end > length + 1e-9 {
                lines.append(.init("Note", "Some labels extend beyond the end of the selection."))
            }
            return AnalysisReport(title: "Regular Interval Markers", lines: lines, labels: labels)
        }
    }
}
