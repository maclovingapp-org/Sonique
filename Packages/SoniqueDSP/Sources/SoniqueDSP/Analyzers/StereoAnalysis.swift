import Accelerate
import Foundation

extension MeasureKit {
    /// Phase correlation, balance, width and mono compatibility of a stereo signal, plus
    /// vectorscope (goniometer) points. Used by the Stereo Analysis analyzer and the live
    /// phase-correlation / vectorscope panel.
    public enum StereoAnalysis {
        public struct Result: Sendable, Hashable {
            /// Pearson correlation of L and R without mean removal (the meter convention):
            /// +1 identical, 0 uncorrelated, −1 polarity-inverted.
            public var correlation: Double
            /// −1 (all left) … 0 (centred) … +1 (all right), from channel energies.
            public var balance: Double
            /// Right RMS minus left RMS, dB (positive = right louder).
            public var balanceDB: Double
            /// Side RMS / mid RMS: 0 mono, 1 uncorrelated equal channels, ∞ anti-phase.
            public var width: Double
            /// Level change when folded to mono ((L+R)/2) relative to the average channel
            /// power: 0 dB identical, −3 dB uncorrelated, −∞ anti-phase.
            public var monoLossDB: Double
            /// True when the mono fold-down loses at most 3.5 dB.
            public var isMonoCompatible: Bool
            public var leftRMSdB: Double
            public var rightRMSdB: Double
        }

        /// A goniometer point: `mid` = (L+R)/√2 (vertical), `side` = (L−R)/√2. Plot `x = −side`
        /// so a left-only signal leans to the upper left.
        public struct VectorscopePoint: Sendable, Hashable {
            public var side: Float
            public var mid: Float
            public init(side: Float, mid: Float) {
                self.side = side
                self.mid = mid
            }
        }

        /// Running energy sums; feed blocks with `add`, read `result` at any time.
        public struct Accumulator: Sendable, Hashable {
            public private(set) var sumLL = 0.0
            public private(set) var sumRR = 0.0
            public private(set) var sumLR = 0.0
            public private(set) var count = 0

            public init() {}

            public mutating func add(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count n: Int) {
                guard n > 0 else { return }
                var dot: Float = 0
                vDSP_dotpr(left, 1, right, 1, &dot, vDSP_Length(n))
                sumLL += Double(VectorOps.sumOfSquares(left, n))
                sumRR += Double(VectorOps.sumOfSquares(right, n))
                sumLR += Double(dot)
                count += n
            }

            public var result: Result {
                let eL = sumLL, eR = sumRR, eLR = sumLR
                let denom = (eL * eR).squareRoot()
                let correlation = denom > 0 ? min(max(eLR / denom, -1), 1) : (eL + eR > 0 ? 0 : 1)
                let total = eL + eR
                let balance = total > 0 ? (eR - eL) / total : 0
                let mid = max(eL + eR + 2 * eLR, 0), side = max(eL + eR - 2 * eLR, 0)
                let width = mid > 0 ? (side / mid).squareRoot() : (side > 0 ? .infinity : 0)
                let monoLoss = total > 0 ? Decibels.fromPower((mid / 4) / (total / 2)) : 0
                let n = Double(max(count, 1))
                let lDB = Decibels.fromPower(eL / n), rDB = Decibels.fromPower(eR / n)
                let balanceDB: Double = lDB.isFinite && rDB.isFinite ? rDB - lDB : (lDB.isFinite ? -.infinity : (rDB.isFinite ? .infinity : 0))
                return Result(correlation: correlation, balance: balance, balanceDB: balanceDB, width: width,
                              monoLossDB: monoLoss, isMonoCompatible: monoLoss >= -3.5, leftRMSdB: lDB, rightRMSdB: rDB)
            }
        }

        /// Measures two equal-length channel buffers.
        public static func measure(left: [Float], right: [Float]) -> Result {
            var acc = Accumulator()
            let n = min(left.count, right.count)
            left.withBase { l in right.withBase { r in acc.add(left: l, right: r, count: n) } }
            return acc.result
        }

        /// Up to `maxPoints` evenly decimated vectorscope points of a stereo buffer.
        public static func vectorscope(left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>, maxPoints: Int = 2048) -> [VectorscopePoint] {
            let n = min(left.count, right.count)
            guard n > 0, maxPoints > 0 else { return [] }
            let stride = max(n / maxPoints, 1)
            let s = Float(0.5.squareRoot())
            var points = [VectorscopePoint]()
            points.reserveCapacity(min(n / stride + 1, maxPoints))
            var i = 0
            while i < n && points.count < maxPoints {
                let l = left[i], r = right[i]
                points.append(VectorscopePoint(side: (l - r) * s, mid: (l + r) * s))
                i += stride
            }
            return points
        }

        public static func vectorscope(left: [Float], right: [Float], maxPoints: Int = 2048) -> [VectorscopePoint] {
            left.withUnsafeBufferPointer { l in right.withUnsafeBufferPointer { r in vectorscope(left: l, right: r, maxPoints: maxPoints) } }
        }
    }

    /// Analyze ▸ Stereo Analysis (Sonique).
    static let stereoAnalysisDescriptor = EffectDescriptor(
        id: "sonique.stereoAnalysis",
        name: "Stereo Analysis",
        category: .analyzer,
        kind: .analyzer,
        summary: "Measures phase correlation, balance, stereo width and mono compatibility.",
        params: [],
        offline: { _ in StereoAnalyzer() })

    final class StereoAnalyzer: Analyzer {
        private static let plotPoints = 2048
        private var accumulator = StereoAnalysis.Accumulator()
        private var points: [CurvePoint] = []
        private var stride = 1

        override func start() throws {
            accumulator = StereoAnalysis.Accumulator()
            points = []
            stride = max(Int(totalFrames) / StereoAnalyzer.plotPoints, 1)
        }

        override func consume(_ chunk: AudioChunk) {
            let l = chunk.channels[0]
            let r = chunk.channels[min(1, chunk.channels.count - 1)]
            accumulator.add(left: l.base, right: r.base, count: chunk.frameCount)
            let s = 0.5.squareRoot()
            var i = (stride - Int(chunk.startFrame % Int64(stride))) % stride
            while i < chunk.frameCount && points.count < StereoAnalyzer.plotPoints {
                let lv = Double(l[i]), rv = Double(r[i])
                points.append(CurvePoint(x: -(lv - rv) * s, y: (lv + rv) * s))
                i += stride
            }
        }

        override func makeReport() -> AnalysisReport {
            let r = accumulator.result
            var lines = [
                AnalysisReport.Line("Phase correlation", String(format: "%+.3f", r.correlation)),
                AnalysisReport.Line("Balance", balanceText(r)),
                AnalysisReport.Line("Width (side/mid)", r.width.isFinite ? String(format: "%.2f", r.width) : "∞ (anti-phase)"),
                AnalysisReport.Line("Mono fold-down", formatDB(r.monoLossDB)),
                AnalysisReport.Line("Mono compatible", r.isMonoCompatible ? "Yes" : "No"),
                AnalysisReport.Line("Left RMS", formatDB(r.leftRMSdB)),
                AnalysisReport.Line("Right RMS", formatDB(r.rightRMSdB)),
            ]
            if channelCount < 2 { lines.insert(.init("Note", "Mono selection: both sides are identical."), at: 0) }
            let plot = ResponseCurve(kind: .shape, points: points, xRange: -1...1, yRange: -1...1, xLabel: "Side (L ← → R)", yLabel: "Mid")
            let text = lines.map { "\($0.label): \($0.value)" }.joined(separator: "\n") + "\n"
            return AnalysisReport(title: "Stereo Analysis", lines: lines, plot: plot, passed: r.isMonoCompatible, exportText: text)
        }

        private func balanceText(_ r: StereoAnalysis.Result) -> String {
            guard r.balanceDB.isFinite else { return r.balance < 0 ? "Left only" : (r.balance > 0 ? "Right only" : "Centre (silent)") }
            if abs(r.balanceDB) < 0.05 { return "Centre" }
            return String(format: "%.2f dB %@", abs(r.balanceDB), r.balanceDB > 0 ? "right" : "left")
        }
    }
}
