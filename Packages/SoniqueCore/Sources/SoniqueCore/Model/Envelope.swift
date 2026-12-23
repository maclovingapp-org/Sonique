import Foundation

/// One automation point. `curve` bends the segment that *ends* at this point
/// (0 = straight, >0 bows up, <0 bows down), set by ⌘-dragging.
public struct EnvelopePoint: Hashable, Codable, Sendable {
    public var time: Double
    public var value: Double
    public var curve: Double

    public init(time: Double, value: Double, curve: Double = 0) {
        self.time = time
        self.value = value
        self.curve = curve
    }
}

/// Piecewise automation curve (clip volume envelopes, the time track).
public struct Envelope: Hashable, Codable, Sendable {
    public enum Interpolation: String, Codable, Sendable, CaseIterable { case linear, logarithmic }

    public var points: [EnvelopePoint]
    public var defaultValue: Double
    public var interpolation: Interpolation
    public var minValue: Double
    public var maxValue: Double

    public init(points: [EnvelopePoint] = [], defaultValue: Double = 1, interpolation: Interpolation = .linear, minValue: Double = 0, maxValue: Double = 2) {
        self.points = points.sorted { $0.time < $1.time }
        self.defaultValue = defaultValue
        self.interpolation = interpolation
        self.minValue = minValue
        self.maxValue = maxValue
    }

    public var isFlat: Bool { points.isEmpty || points.allSatisfy { abs($0.value - defaultValue) < 1e-9 } }

    /// Value at time `t` (same time base as the points).
    public func value(at t: Double) -> Double {
        guard let first = points.first, let last = points.last else { return defaultValue }
        if t <= first.time { return first.value }
        if t >= last.time { return last.value }
        var lo = 0, hi = points.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if points[mid].time <= t { lo = mid } else { hi = mid }
        }
        let a = points[lo], b = points[hi]
        let span = b.time - a.time
        var f = span > 0 ? (t - a.time) / span : 1
        if b.curve != 0 {
            // Power-curve bend: curve in -1...1 maps to exponent 4^curve.
            f = pow(f, pow(4, -b.curve))
        }
        switch interpolation {
        case .linear:
            return a.value + (b.value - a.value) * f
        case .logarithmic:
            let la = log(max(a.value, 1e-6)), lb = log(max(b.value, 1e-6))
            return exp(la + (lb - la) * f)
        }
    }

    /// Fills `out` with values sampled at `start + i·step` (fast path for rendering).
    public func fill(_ out: UnsafeMutablePointer<Float>, count: Int, start: Double, step: Double) {
        if points.isEmpty {
            out.update(repeating: Float(defaultValue), count: count)
            return
        }
        for i in 0..<count { out[i] = Float(value(at: start + Double(i) * step)) }
    }

    public mutating func insert(_ p: EnvelopePoint) {
        let idx = points.firstIndex { $0.time > p.time } ?? points.count
        points.insert(p, at: idx)
    }

    /// Shifts all points by `delta` and removes those outside `range` (after shifting).
    public func shifted(by delta: Double) -> Envelope {
        var e = self
        e.points = points.map { EnvelopePoint(time: $0.time + delta, value: $0.value, curve: $0.curve) }
        return e
    }

    /// Scales point times (used when a clip is time-stretched).
    public func scaled(by factor: Double) -> Envelope {
        var e = self
        e.points = points.map { EnvelopePoint(time: $0.time * factor, value: $0.value, curve: $0.curve) }
        return e
    }
}

/// Shape of a clip fade handle.
public enum FadeShape: String, Codable, Sendable, CaseIterable {
    case linear, logarithmic, exponential, sCurve, cosine

    /// Gain for normalized position `x` in 0...1 of a fade-in.
    @inline(__always) public func gain(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        switch self {
        case .linear: return t
        case .logarithmic: return log10(1 + 9 * t)
        case .exponential: return (pow(10, t * 2) - 1) / 99
        case .sCurve: return t * t * (3 - 2 * t)
        case .cosine: return sin(t * .pi / 2)
        }
    }
}

/// A clip fade: length on the timeline plus shape.
public struct Fade: Hashable, Codable, Sendable {
    public var length: Double
    public var shape: FadeShape

    public init(length: Double = 0, shape: FadeShape = .sCurve) {
        self.length = length
        self.shape = shape
    }

    public static let none = Fade()
}
