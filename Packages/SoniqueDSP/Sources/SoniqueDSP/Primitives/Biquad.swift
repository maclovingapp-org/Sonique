import Foundation

/// Normalized biquad coefficients (a0 = 1), RBJ Audio-EQ-Cookbook designs.
public struct BiquadCoefficients: Sendable, Hashable {
    public var b0: Double, b1: Double, b2: Double, a1: Double, a2: Double

    public init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
    }

    public static let identity = BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    public enum Shape: String, CaseIterable, Sendable, Codable {
        case lowPass, highPass, bandPass, notch, peaking, lowShelf, highShelf, allPass
    }

    /// Designs a cookbook filter. `q` is the quality factor (for shelves, the shelf slope S).
    public static func design(_ shape: Shape, frequency: Double, sampleRate: Double, q: Double = 0.7071, gainDB: Double = 0) -> BiquadCoefficients {
        let f = min(max(frequency, 1), sampleRate * 0.49)
        let w0 = 2 * Double.pi * f / sampleRate
        let cw = cos(w0), sw = sin(w0)
        let A = pow(10, gainDB / 40)
        let qq = max(q, 1e-4)
        let alpha = sw / (2 * qq)
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a0 = 1.0, a1 = 0.0, a2 = 0.0
        switch shape {
        case .lowPass:
            b0 = (1 - cw) / 2; b1 = 1 - cw; b2 = (1 - cw) / 2
            a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
        case .highPass:
            b0 = (1 + cw) / 2; b1 = -(1 + cw); b2 = (1 + cw) / 2
            a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
        case .bandPass:
            b0 = alpha; b1 = 0; b2 = -alpha
            a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
        case .notch:
            b0 = 1; b1 = -2 * cw; b2 = 1
            a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
        case .allPass:
            b0 = 1 - alpha; b1 = -2 * cw; b2 = 1 + alpha
            a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
        case .peaking:
            b0 = 1 + alpha * A; b1 = -2 * cw; b2 = 1 - alpha * A
            a0 = 1 + alpha / A; a1 = -2 * cw; a2 = 1 - alpha / A
        case .lowShelf, .highShelf:
            let S = qq
            let alphaS = sw / 2 * sqrt((A + 1 / A) * (1 / S - 1) + 2)
            let sq = 2 * sqrt(A) * alphaS
            if shape == .lowShelf {
                b0 = A * ((A + 1) - (A - 1) * cw + sq)
                b1 = 2 * A * ((A - 1) - (A + 1) * cw)
                b2 = A * ((A + 1) - (A - 1) * cw - sq)
                a0 = (A + 1) + (A - 1) * cw + sq
                a1 = -2 * ((A - 1) + (A + 1) * cw)
                a2 = (A + 1) + (A - 1) * cw - sq
            } else {
                b0 = A * ((A + 1) + (A - 1) * cw + sq)
                b1 = -2 * A * ((A - 1) + (A + 1) * cw)
                b2 = A * ((A + 1) + (A - 1) * cw - sq)
                a0 = (A + 1) - (A - 1) * cw + sq
                a1 = 2 * ((A - 1) - (A + 1) * cw)
                a2 = (A + 1) - (A - 1) * cw - sq
            }
        }
        return BiquadCoefficients(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    /// First-order (6 dB/oct) low- or high-pass expressed as a biquad.
    public static func firstOrder(highPass: Bool, frequency: Double, sampleRate: Double) -> BiquadCoefficients {
        let k = tan(Double.pi * min(frequency, sampleRate * 0.49) / sampleRate)
        let norm = 1 / (1 + k)
        if highPass {
            return BiquadCoefficients(b0: norm, b1: -norm, b2: 0, a1: (k - 1) * norm, a2: 0)
        }
        return BiquadCoefficients(b0: k * norm, b1: k * norm, b2: 0, a1: (k - 1) * norm, a2: 0)
    }

    /// Magnitude response in dB at `frequency`.
    public func magnitudeDB(at frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
        let nr = b0 + b1 * c1 + b2 * c2, ni = -(b1 * s1 + b2 * s2)
        let dr = 1 + a1 * c1 + a2 * c2, di = -(a1 * s1 + a2 * s2)
        let mag2 = (nr * nr + ni * ni) / max(dr * dr + di * di, 1e-300)
        return 10 * log10(max(mag2, 1e-30))
    }
}

/// Transposed direct-form II biquad state for one channel. Real-time safe.
///
/// Recursive filters are inherently sample-serial, so this is one of the few scalar DSP
/// loops in Sonique (vDSP's biquad cannot smoothly retune coefficients per block).
public struct BiquadState: Sendable {
    public var z1: Double = 0
    public var z2: Double = 0

    public init() {}

    public mutating func reset() {
        z1 = 0
        z2 = 0
    }

    @inline(__always)
    public mutating func tick(_ x: Double, _ c: BiquadCoefficients) -> Double {
        let y = c.b0 * x + z1
        z1 = c.b1 * x - c.a1 * y + z2
        z2 = c.b2 * x - c.a2 * y
        return y
    }

    /// Filters `count` samples in place.
    @inline(__always)
    public mutating func process(_ buffer: UnsafeMutablePointer<Float>, count: Int, _ c: BiquadCoefficients) {
        var a = z1, b = z2
        for i in 0..<count {
            let x = Double(buffer[i])
            let y = c.b0 * x + a
            a = c.b1 * x - c.a1 * y + b
            b = c.b2 * x - c.a2 * y
            buffer[i] = Float(y)
        }
        // Flush denormals, and start over after a NaN or infinity instead of passing it on forever.
        z1 = abs(a) < 1e-25 || !a.isFinite ? 0 : a
        z2 = abs(b) < 1e-25 || !b.isFinite ? 0 : b
    }
}

/// A cascade of biquads (higher-order Butterworth/Chebyshev, steep HP/LP).
public struct BiquadCascade: Sendable {
    public var sections: [BiquadCoefficients]
    public var states: [[BiquadState]]   // [channel][section]

    public init(sections: [BiquadCoefficients], channels: Int) {
        self.sections = sections
        states = Array(repeating: Array(repeating: BiquadState(), count: sections.count), count: channels)
    }

    public mutating func process(channel: Int, _ buffer: UnsafeMutablePointer<Float>, count: Int) {
        for s in 0..<sections.count {
            states[channel][s].process(buffer, count: count, sections[s])
        }
    }

    public mutating func reset() {
        for c in states.indices { for s in states[c].indices { states[c][s].reset() } }
    }

    public func magnitudeDB(at f: Double, sampleRate: Double) -> Double {
        sections.reduce(0) { $0 + $1.magnitudeDB(at: f, sampleRate: sampleRate) }
    }

    /// Butterworth low/high-pass of even or odd `order` as cascaded sections.
    public static func butterworth(highPass: Bool, order: Int, frequency: Double, sampleRate: Double) -> [BiquadCoefficients] {
        var out = [BiquadCoefficients]()
        let pairs = order / 2
        for k in 0..<pairs {
            // Pole-pair angles: (2k+1)π/2N for even orders, (k+1)π/N for odd orders.
            let theta = order % 2 == 0 ? Double.pi * (2 * Double(k) + 1) / (2 * Double(order)) : Double.pi * Double(k + 1) / Double(order)
            let q = 1 / (2 * cos(theta))
            out.append(.design(highPass ? .highPass : .lowPass, frequency: frequency, sampleRate: sampleRate, q: q))
        }
        if order % 2 == 1 { out.append(.firstOrder(highPass: highPass, frequency: frequency, sampleRate: sampleRate)) }
        return out
    }
}
