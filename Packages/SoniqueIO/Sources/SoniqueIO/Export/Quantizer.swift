import Foundation
import SoniqueDSP

/// Float → integer reduction with optional dither: rectangular (±½ LSB), triangular (TPDF, ±1 LSB) or
/// noise-shaped (TPDF plus error feedback: 9th-order F-weighted filter at 44.1/48 kHz, first-order otherwise).
struct Quantizer {
    let bits: Int
    let dither: DitherType
    let channels: Int
    private let scale: Double
    private let maxValue: Double
    private let minValue: Double
    private let coefficients: [Double]
    private var errors: [[Double]]
    private var random: [FastRandom]

    /// Wannamaker's F-weighted 9-tap noise-shaping filter (as used by SoX for 44.1 kHz).
    static let fWeighted: [Double] = [2.412, -3.370, 3.937, -4.174, 3.353, -2.205, 1.281, -0.569, 0.0847]

    init(bits: Int, dither: DitherType, channels: Int, sampleRate: Double) {
        self.bits = bits
        self.dither = dither
        self.channels = channels
        scale = pow(2, Double(bits - 1))
        maxValue = scale - 1
        minValue = -scale
        coefficients = dither == .shaped ? ((44_000...48_100).contains(sampleRate) ? Quantizer.fWeighted : [1]) : []
        errors = [[Double]](repeating: [Double](repeating: 0, count: max(coefficients.count, 1)), count: channels)
        random = (0..<channels).map { FastRandom(seed: 0x5EED_0000 &+ UInt64($0) &* 0x9E37_79B9) }
    }

    @inline(__always) private mutating func uniform(_ c: Int) -> Double {
        Double(random[c].next() >> 11) * 0x1p-53 - 0.5
    }

    /// Quantizes one channel of `n` samples into `out[i * step]` as integers in `[-2^(bits-1), 2^(bits-1) - 1]`.
    mutating func quantize(_ x: UnsafePointer<Float>, channel c: Int, count n: Int, into out: UnsafeMutablePointer<Int32>, step: Int) {
        switch dither {
        case .none:
            for i in 0..<n { out[i * step] = clampRound(Double(x[i]) * scale) }
        case .rectangle:
            for i in 0..<n { out[i * step] = clampRound(Double(x[i]) * scale + uniform(c)) }
        case .triangle:
            for i in 0..<n { out[i * step] = clampRound(Double(x[i]) * scale + uniform(c) + uniform(c)) }
        case .shaped:
            let taps = coefficients.count
            var history = errors[c]
            for i in 0..<n {
                var w = Double(x[i]) * scale
                for k in 0..<taps { w -= coefficients[k] * history[k] }
                let q = clampRound(w + uniform(c) + uniform(c))
                let e = min(max(Double(q) - w, -4), 4)
                for k in stride(from: taps - 1, to: 0, by: -1) { history[k] = history[k - 1] }
                history[0] = e
                out[i * step] = q
            }
            errors[c] = history
        }
    }

    @inline(__always) private func clampRound(_ v: Double) -> Int32 {
        Int32(min(max(v.rounded(), minValue), maxValue))
    }
}
