import Accelerate
import Foundation

extension MeasureKit {
    /// Base class for analyzers: requests an analysis pass, emits no audio, and builds its
    /// `AnalysisReport` once (on `finish`, or lazily on the first `report()` call).
    class Analyzer: OfflineProcessor {
        private(set) var sampleRate: Double = 48_000
        private(set) var channelCount = 1
        /// Frames the host announced for the region.
        private(set) var totalFrames: Int64 = 0
        private(set) var context = EffectContext()
        /// Frames consumed by `analyze` so far.
        private(set) var framesAnalyzed: Int64 = 0
        private var cached: AnalysisReport?

        var needsAnalysisPass: Bool { true }

        func prepare(format: AudioFormatInfo, context: EffectContext) throws {
            sampleRate = format.sampleRate
            channelCount = max(format.channelCount, 1)
            totalFrames = max(format.totalFrames, 0)
            self.context = context
            framesAnalyzed = 0
            cached = nil
            try start()
        }

        func analyze(_ chunk: AudioChunk) throws {
            guard chunk.frameCount > 0, !chunk.channels.isEmpty else { return }
            consume(chunk)
            framesAnalyzed += Int64(chunk.frameCount)
        }

        /// Analyzers produce no audio.
        func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {}

        func finish(into output: inout AudioOutput) throws {
            if cached == nil { cached = makeReport() }
        }

        func report() -> AnalysisReport? {
            if cached == nil { cached = makeReport() }
            return cached
        }

        /// Seconds analyzed (falls back to the announced length before any audio arrived).
        var duration: Double { Double(framesAnalyzed > 0 ? framesAnalyzed : totalFrames) / sampleRate }

        // MARK: Subclass hooks

        func start() throws {}
        func consume(_ chunk: AudioChunk) {}
        func makeReport() -> AnalysisReport { AnalysisReport(title: "") }
    }

    /// Formats a dB value with `decimals` places ("−∞ dB" for silence).
    static func formatDB(_ value: Double, decimals: Int = 2, unit: String = "dB") -> String {
        guard value.isFinite else { return value < 0 ? "-∞ \(unit)" : "∞ \(unit)" }
        return String(format: "%.\(decimals)f \(unit)", value)
    }

    /// Formats seconds as "12.345 s".
    static func formatSeconds(_ value: Double) -> String { String(format: "%.3f s", value) }

    /// Replaces `##` (optionally followed by a start number such as `##1` or `##01`, whose digit
    /// count sets zero padding) with the 0-based `index` offset from that start number.
    public static func numberedLabel(_ template: String, index: Int) -> String {
        guard let range = template.range(of: "##") else { return template }
        var digitsEnd = range.upperBound
        while digitsEnd < template.endIndex, template[digitsEnd].isNumber { digitsEnd = template.index(after: digitsEnd) }
        let digits = String(template[range.upperBound..<digitsEnd])
        let startNumber = Int(digits) ?? 1
        let number = String(startNumber + index)
        let padded = String(repeating: "0", count: max(digits.count - number.count, 0)) + number
        return template.replacingCharacters(in: range.lowerBound..<digitsEnd, with: padded)
    }

    /// Streams per-frame (hop-sized) level measurements of a multichannel signal: the channels
    /// are summed first (`.sum`) or measured separately and the loudest taken (`.max`).
    final class LevelEnvelope {
        enum Measure { case peak, average, rms }
        enum Combine { case sum, max }

        let hop: Int
        let measure: Measure
        let combine: Combine
        private(set) var values: [Float] = []
        private var peak: [Float] = []
        private var sumAbs: [Double] = []
        private var sumSq: [Double] = []
        private var fill = 0
        private var mono: [Float] = []

        init(hop: Int, measure: Measure, combine: Combine) {
            self.hop = max(hop, 1)
            self.measure = measure
            self.combine = combine
        }

        /// Seconds per value.
        func frameDuration(sampleRate: Double) -> Double { Double(hop) / sampleRate }

        func add(_ chunk: AudioChunk) {
            let lanes = combine == .sum ? 1 : chunk.channels.count
            if peak.count != lanes {
                peak = Array(repeating: 0, count: lanes)
                sumAbs = Array(repeating: 0, count: lanes)
                sumSq = Array(repeating: 0, count: lanes)
            }
            var offset = 0
            let n = chunk.frameCount
            while offset < n {
                let m = min(hop - fill, n - offset)
                if combine == .sum {
                    if mono.count < m { mono = [Float](repeating: 0, count: max(m, hop)) }
                    mono.withMutableBase { dst in
                        dst.update(from: chunk.channels[0].base + offset, count: m)
                        for c in 1..<max(chunk.channels.count, 1) { VectorOps.mixAdd(chunk.channels[c].base + offset, into: dst, m) }
                        accumulate(lane: 0, dst, m)
                    }
                } else {
                    for c in 0..<lanes { accumulate(lane: c, chunk.channels[c].base + offset, m) }
                }
                fill += m
                offset += m
                if fill == hop { emit() }
            }
        }

        /// Emits the final partial frame.
        func finish() { if fill > 0 { emit() } }

        private func accumulate(lane: Int, _ p: UnsafePointer<Float>, _ m: Int) {
            switch measure {
            case .peak: peak[lane] = Swift.max(peak[lane], VectorOps.peak(p, m))
            case .average:
                var s: Float = 0
                vDSP_svemg(p, 1, &s, vDSP_Length(m))
                sumAbs[lane] += Double(s)
            case .rms: sumSq[lane] += Double(VectorOps.sumOfSquares(p, m))
            }
        }

        private func emit() {
            var v: Float = 0
            for lane in peak.indices {
                let x: Double = switch measure {
                case .peak: Double(peak[lane])
                case .average: sumAbs[lane] / Double(fill)
                case .rms: (sumSq[lane] / Double(fill)).squareRoot()
                }
                v = Swift.max(v, Float(x))
                peak[lane] = 0
                sumAbs[lane] = 0
                sumSq[lane] = 0
            }
            values.append(v)
            fill = 0
        }
    }

    /// Runs of consecutive frames at or above `threshold`, merged when separated by fewer than
    /// `minGap` quiet frames. Returned as half-open frame ranges.
    static func soundRuns(_ values: [Float], threshold: Float, minGap: Int) -> [Range<Int>] {
        var runs = [Range<Int>]()
        var start: Int?
        for (i, v) in values.enumerated() {
            if v >= threshold {
                if start == nil { start = i }
            } else if let s = start {
                runs.append(s..<i)
                start = nil
            }
        }
        if let s = start { runs.append(s..<values.count) }
        var merged = [Range<Int>]()
        for r in runs {
            if let last = merged.last, r.lowerBound - last.upperBound < minGap {
                merged[merged.count - 1] = last.lowerBound..<r.upperBound
            } else {
                merged.append(r)
            }
        }
        return merged
    }
}
