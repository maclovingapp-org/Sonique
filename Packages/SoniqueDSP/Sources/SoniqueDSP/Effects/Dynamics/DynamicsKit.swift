import Foundation
import os

/// Shared building blocks for the volume & compression, fading, EQ & filter and
/// noise-removal & repair effects.
///
/// Everything that several of those effects share lives in this caseless namespace so it
/// cannot collide with helpers added by other effect families.
public enum DynamicsKit {
    static let logger = Logger(subsystem: "com.macloving.sonique", category: "DSP.Dynamics")
    static let signposter = OSSignposter(subsystem: "com.macloving.sonique", category: "DSP.Dynamics")
}

// MARK: - Errors

extension DynamicsKit {
    /// Failures reported by family-A effects (shown to the user by the effect sheet).
    public enum EffectError: Error, Sendable, Equatable, LocalizedError {
        /// The selection is longer than the effect can handle (Repair: 128 samples).
        case selectionTooLong(maximumFrames: Int)
        /// The selection is too short for the algorithm (Click Removal needs more than half a window).
        case selectionTooShort(minimumFrames: Int)
        /// Noise Reduction was applied before "Get Noise Profile".
        case missingNoiseProfile
        /// Auto Duck was applied without a control track.
        case missingSidechain

        public var errorDescription: String? {
            switch self {
            case let .selectionTooLong(n):
                "The selection is too long. This effect works on at most \(n) samples."
            case let .selectionTooShort(n):
                "The selection is too short. Select at least \(n) samples."
            case .missingNoiseProfile:
                "Select a few seconds of just noise and choose Get Noise Profile first."
            case .missingSidechain:
                "Auto Duck needs a control track below the selected audio."
            }
        }
    }
}

// MARK: - Response curves

extension DynamicsKit {
    /// Log-spaced frequencies from 20 Hz up to min(20 kHz, 0.499·fs).
    static func logFrequencies(sampleRate: Double, count: Int = 240) -> [Double] {
        let lo = 20.0
        let hi = max(min(20_000, sampleRate * 0.499), lo * 2)
        let n = max(count, 2)
        return (0..<n).map { lo * pow(hi / lo, Double($0) / Double(n - 1)) }
    }

    /// Magnitude response (dB vs log Hz) for the effect sheet graph.
    static func frequencyResponse(sampleRate: Double, yRange: ClosedRange<Double> = -30...30, _ magnitudeDB: (Double) -> Double) -> ResponseCurve {
        let freqs = logFrequencies(sampleRate: sampleRate)
        let points = freqs.map { CurvePoint(x: $0, y: max(magnitudeDB($0), -200)) }
        return ResponseCurve(kind: .frequencyResponse, points: points, logX: true,
                             xRange: (freqs.first ?? 20)...(freqs.last ?? 20_000), yRange: yRange,
                             xLabel: "Frequency (Hz)", yLabel: "Gain (dB)")
    }

    /// Static input → output level curve in dB.
    static func transferCurve(range: ClosedRange<Double> = -80...0, outputRange: ClosedRange<Double>? = nil, _ outputDB: (Double) -> Double) -> ResponseCurve {
        let n = 161
        let points = (0..<n).map { i -> CurvePoint in
            let x = range.lowerBound + (range.upperBound - range.lowerBound) * Double(i) / Double(n - 1)
            return CurvePoint(x: x, y: outputDB(x))
        }
        return ResponseCurve(kind: .transfer, points: points, xRange: range, yRange: outputRange ?? range,
                             xLabel: "Input (dB)", yLabel: "Output (dB)")
    }

    /// Gain (linear, 0…1 unless noted) against normalized position 0…1 across the selection.
    static func shapeCurve(yRange: ClosedRange<Double> = 0...1, _ gain: (Double) -> Double) -> ResponseCurve {
        let n = 201
        let points = (0..<n).map { i -> CurvePoint in
            let u = Double(i) / Double(n - 1)
            return CurvePoint(x: u, y: gain(u))
        }
        return ResponseCurve(kind: .shape, points: points, xRange: 0...1, yRange: yRange,
                             xLabel: "Position", yLabel: "Gain")
    }
}

// MARK: - Static gain curves

extension DynamicsKit {
    /// Downward-compressor static curve with a quadratic soft knee (Giannoulis et al. 2012),
    /// the curve used by Audacity 3.6's Compressor.
    public struct GainComputer: Sendable, Hashable {
        public var thresholdDB: Double
        public var ratio: Double
        public var kneeDB: Double

        public init(thresholdDB: Double, ratio: Double, kneeDB: Double) {
            self.thresholdDB = thresholdDB
            self.ratio = max(ratio, 1)
            self.kneeDB = max(kneeDB, 0)
        }

        /// Output level (dB) for a steady input level (dB).
        @inline(__always)
        public func outputDB(_ x: Double) -> Double {
            let over = x - thresholdDB
            if kneeDB > 0, abs(over) <= kneeDB / 2 {
                let t = over + kneeDB / 2
                return x + (1 / ratio - 1) * t * t / (2 * kneeDB)
            }
            return over <= 0 ? x : thresholdDB + over / ratio
        }

        /// Gain change (dB, ≤ 0) applied at a steady input level.
        @inline(__always)
        public func gainDB(_ x: Double) -> Double { outputDB(x) - x }
    }

    /// Brick-wall limiter curve: identity below `ceilingDB − kneeDB`, then an exponential
    /// approach that never exceeds `ceilingDB` (hard knee when `kneeDB == 0`).
    public struct LimiterCurve: Sendable, Hashable {
        public var ceilingDB: Double
        public var kneeDB: Double

        public init(ceilingDB: Double, kneeDB: Double) {
            self.ceilingDB = ceilingDB
            self.kneeDB = max(kneeDB, 0)
        }

        @inline(__always)
        public func outputDB(_ x: Double) -> Double {
            guard kneeDB > 0 else { return min(x, ceilingDB) }
            let start = ceilingDB - kneeDB
            guard x > start else { return x }
            return ceilingDB - kneeDB * exp(-(x - start) / kneeDB)
        }
    }

    /// One-pole smoothing coefficient for a time constant in seconds (0 → instant).
    @inline(__always)
    static func onePole(seconds: Double, sampleRate: Double) -> Double {
        seconds <= 0 ? 0 : exp(-1 / (seconds * sampleRate))
    }
}

// MARK: - Buffer helpers

extension DynamicsKit {
    /// Appends `chunk.frameCount` frames to every output channel, copying the matching input
    /// channel (the last one when the input has fewer) before `body` edits them in place.
    static func appendCopy(_ chunk: AudioChunk, into output: inout AudioOutput, _ body: (_ channel: Int, _ buffer: UnsafeMutablePointer<Float>, _ count: Int) -> Void) {
        let n = chunk.frameCount
        guard n > 0, !chunk.channels.isEmpty else { return }
        output.appendFrames(count: n) { c, buf in
            let src = chunk.channels[min(c, chunk.channels.count - 1)]
            buf.base.update(from: src.base, count: n)
            body(c, buf.base, n)
        }
    }

    /// Solves the dense linear system `a·x = b` (row-major n×n) with partial pivoting.
    /// Returns nil when the matrix is numerically singular.
    static func solveLinearSystem(_ a: [Double], _ b: [Double], n: Int) -> [Double]? {
        var m = a
        var x = b
        for col in 0..<n {
            var pivot = col
            var best = abs(m[col * n + col])
            for r in (col + 1)..<n where abs(m[r * n + col]) > best {
                best = abs(m[r * n + col])
                pivot = r
            }
            guard best > 1e-300 else { return nil }
            if pivot != col {
                for k in 0..<n { m.swapAt(col * n + k, pivot * n + k) }
                x.swapAt(col, pivot)
            }
            let inv = 1 / m[col * n + col]
            for r in (col + 1)..<n {
                let f = m[r * n + col] * inv
                guard f != 0 else { continue }
                for k in col..<n { m[r * n + k] -= f * m[col * n + k] }
                x[r] -= f * x[col]
            }
        }
        for col in stride(from: n - 1, through: 0, by: -1) {
            var s = x[col]
            for k in (col + 1)..<n { s -= m[col * n + k] * x[k] }
            x[col] = s / m[col * n + col]
        }
        return x
    }
}
