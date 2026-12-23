import Foundation

extension MeasureKit {
    /// Analyze ▸ Beat Finder (Audacity 3.7 beat.ny).
    static let beatFinderDescriptor = EffectDescriptor(
        id: "sonique.beatFinder",
        name: "Beat Finder",
        category: .analyzer,
        kind: .analyzer,
        summary: "Places a marker at every beat that rises above a threshold.",
        params: [
            ParamSpec("threshold", "Threshold percentage", .integer(min: 5, max: 100, default: 65, unit: .percent),
                      help: "Beats are onsets whose envelope exceeds this share of the loudest envelope peak."),
        ],
        offline: { p in BeatFinderAnalyzer(thresholdPercent: Double(p.int("threshold", 65))) })

    /// Beat.ny's detector: the channel sum is low-passed at 50 Hz, followed by a peak envelope
    /// (10 ms rise, 100 ms fall), sampled at 1 kHz and smoothed by a 10 Hz low-pass. A label
    /// "B" is placed wherever that envelope rises through `threshold` × its maximum.
    final class BeatFinderAnalyzer: Analyzer {
        private let thresholdPercent: Double
        private var lp50 = BiquadState()
        private var lp10 = BiquadState()
        private var lp50Coefficients = BiquadCoefficients.identity
        private var lp10Coefficients = BiquadCoefficients.identity
        private var attack = 0.0, release = 0.0
        private var follower = 0.0
        private var decimationStep = 1.0
        private var decimationPhase = 0.0
        /// The envelope at 1 kHz.
        private(set) var envelope: [Float] = []

        init(thresholdPercent: Double) { self.thresholdPercent = thresholdPercent }

        override func start() throws {
            lp50Coefficients = BiquadCoefficients.firstOrder(highPass: false, frequency: 50, sampleRate: sampleRate)
            lp10Coefficients = BiquadCoefficients.firstOrder(highPass: false, frequency: 10, sampleRate: 1000)
            attack = 1 - exp(-1 / (0.01 * sampleRate))
            release = exp(-1 / (0.1 * sampleRate))
            decimationStep = sampleRate / 1000
            decimationPhase = 0
            follower = 0
            lp50.reset()
            lp10.reset()
            envelope = []
            envelope.reserveCapacity(Int(Double(totalFrames) / decimationStep) + 16)
        }

        override func consume(_ chunk: AudioChunk) {
            for i in 0..<chunk.frameCount {
                var x = 0.0
                for ch in chunk.channels { x += Double(ch[i]) }
                let lowpassed = abs(lp50.tick(x, lp50Coefficients))
                follower = lowpassed > follower ? follower + (lowpassed - follower) * attack : follower * release
                decimationPhase += 1
                if decimationPhase >= decimationStep {
                    decimationPhase -= decimationStep
                    envelope.append(Float(lp10.tick(follower, lp10Coefficients)))
                }
            }
        }

        override func makeReport() -> AnalysisReport {
            let peak = envelope.max() ?? 0
            let threshold = Float(thresholdPercent / 100) * peak
            var labels = [AnalysisLabel]()
            var below = true
            if peak > 0 {
                for (i, v) in envelope.enumerated() {
                    if below && v > threshold {
                        let t = Double(i) / 1000
                        labels.append(AnalysisLabel(start: t, end: t, text: "B"))
                    }
                    below = v < threshold
                }
            }
            return AnalysisReport(title: "Beat Finder", lines: [.init("Beats found", "\(labels.count)")], labels: labels)
        }
    }

    /// Analyze ▸ Silence Finder (Audacity legacy silencemarker.ny): a point label "S" shortly
    /// before the end of every silence that lasts at least the minimum duration.
    static let silenceFinderDescriptor = EffectDescriptor(
        id: "sonique.silenceFinder",
        name: "Silence Finder",
        category: .analyzer,
        kind: .analyzer,
        summary: "Places a marker near the end of each long silence.",
        params: [
            ParamSpec("level", "Treat audio below this level as silence", .number(min: -100, max: 0, default: -30, unit: .decibels)),
            ParamSpec("minimumDuration", "Minimum duration of silence", .number(min: 0.1, max: 5, default: 1, unit: .seconds)),
            ParamSpec("labelBefore", "Label placement", .number(min: 0, max: 1, default: 0.3, unit: .seconds),
                      help: "Seconds before the silence ends."),
        ],
        isLegacy: true,
        offline: { p in
            SilenceSoundFinder(mode: .silence(labelBefore: p.number("labelBefore", 0.3)), level: p.number("level", -30),
                               minimumSilence: p.number("minimumDuration", 1))
        })

    /// Analyze ▸ Sound Finder (Audacity legacy soundfinder.ny): numbered region labels around
    /// sounds separated by long enough silences.
    static let soundFinderDescriptor = EffectDescriptor(
        id: "sonique.soundFinder",
        name: "Sound Finder",
        category: .analyzer,
        kind: .analyzer,
        summary: "Places numbered range markers around sounds separated by silence.",
        params: [
            ParamSpec("level", "Treat audio below this level as silence", .number(min: -100, max: 0, default: -30, unit: .decibels)),
            ParamSpec("minimumDuration", "Minimum duration of silence between sounds", .number(min: 0.1, max: 5, default: 1, unit: .seconds)),
            ParamSpec("labelBefore", "Label starting point", .number(min: 0, max: 1, default: 0.1, unit: .seconds),
                      help: "Seconds before the sound starts."),
            ParamSpec("labelAfter", "Label ending point", .number(min: 0, max: 1, default: 0.1, unit: .seconds),
                      help: "Seconds after the sound ends."),
            ParamSpec("finalLabel", "Add a label at the end of the track", .toggle(default: false)),
        ],
        isLegacy: true,
        offline: { p in
            SilenceSoundFinder(mode: .sound(before: p.number("labelBefore", 0.1), after: p.number("labelAfter", 0.1), finalLabel: p.bool("finalLabel")),
                               level: p.number("level", -30), minimumSilence: p.number("minimumDuration", 1))
        })

    /// Shared engine of Silence Finder and Sound Finder: peak level per 10 ms block.
    final class SilenceSoundFinder: Analyzer {
        enum Mode {
            case silence(labelBefore: Double)
            case sound(before: Double, after: Double, finalLabel: Bool)
        }

        private let mode: Mode
        private let threshold: Float
        private let minimumSilence: Double
        private var envelope: LevelEnvelope?

        init(mode: Mode, level: Double, minimumSilence: Double) {
            self.mode = mode
            threshold = Float(Decibels.toLinear(level))
            self.minimumSilence = minimumSilence
        }

        override func start() throws {
            // Silence Finder sums the channels; Sound Finder takes the louder one (as the originals do).
            let combine: LevelEnvelope.Combine = if case .silence = mode { .sum } else { .max }
            envelope = LevelEnvelope(hop: max(Int(sampleRate / 100), 1), measure: .peak, combine: combine)
        }

        override func consume(_ chunk: AudioChunk) { envelope?.add(chunk) }

        override func makeReport() -> AnalysisReport {
            guard let env = envelope else { return AnalysisReport(title: "") }
            env.finish()
            let values = env.values
            let frame = env.frameDuration(sampleRate: sampleRate)
            let minFrames = Int((minimumSilence / frame).rounded())
            let total = duration
            var labels = [AnalysisLabel]()
            switch mode {
            case let .silence(before):
                var silent = 0
                for (i, v) in values.enumerated() {
                    if v < threshold {
                        silent += 1
                    } else {
                        if silent > minFrames { labels.append(point(Double(i) * frame - before)) }
                        silent = 0
                    }
                }
                if silent > minFrames { labels.append(point(min(Double(values.count) * frame, total) - before)) }
                return AnalysisReport(title: "Silence Finder", lines: [.init("Silences found", "\(labels.count)")], labels: labels)
            case let .sound(before, after, finalLabel):
                let runs = soundRuns(values, threshold: threshold, minGap: minFrames + 1)
                for (i, r) in runs.enumerated() {
                    let s = max(Double(r.lowerBound) * frame - before, 0)
                    let e = min(Double(r.upperBound) * frame + after, total)
                    labels.append(AnalysisLabel(start: s, end: e, text: "\(i + 1)"))
                }
                let soundCount = labels.count
                if finalLabel { labels.append(AnalysisLabel(start: total, end: total, text: "End")) }
                return AnalysisReport(title: "Sound Finder", lines: [.init("Sounds found", "\(soundCount)")], labels: labels)
            }
        }

        private func point(_ t: Double) -> AnalysisLabel {
            let x = max(t, 0)
            return AnalysisLabel(start: x, end: x, text: "S")
        }
    }
}
