import Accelerate
import Foundation

/// Streaming arbitrary-ratio band-limited resampler (Kaiser-windowed sinc, polyphase table
/// with linear interpolation between phases).
///
/// Used for clip speed changes, play-at-speed, varispeed drift compensation, and
/// per-clip sample-rate conversion. File import uses AudioConverter's mastering SRC.
public final class SincResampler: @unchecked Sendable {
    public enum Quality: Sendable {
        /// 8 zero crossings, 256 phases — for the audio thread.
        case realtime
        /// 32 zero crossings, 1024 phases — for offline rendering.
        case high
    }

    /// Output rate / input rate. May be changed between calls (varispeed).
    public var ratio: Double
    private let zeroCrossings: Int
    private let phases: Int
    private let cutoff: Double
    private let halfWidth: Int          // taps on each side, in input samples
    private let taps: Int
    private let table: UnsafeMutablePointer<Float>   // (phases + 1) × taps
    private var history: [Float]
    private var position: Double       // read position (input samples) relative to history[0]

    /// - Parameters:
    ///   - ratio: output rate ÷ input rate.
    ///   - minimumRatio: lowest ratio that will ever be set (sets anti-alias cutoff).
    public init(ratio: Double, quality: Quality = .high, minimumRatio: Double? = nil) {
        self.ratio = ratio
        switch quality {
        case .realtime:
            zeroCrossings = 8
            phases = 256
        case .high:
            zeroCrossings = 32
            phases = 1024
        }
        cutoff = min(1, minimumRatio ?? ratio) * 0.95
        halfWidth = Int((Double(zeroCrossings) / cutoff).rounded(.up))
        taps = 2 * halfWidth
        table = .allocate(capacity: (phases + 1) * taps)
        let beta = quality == .high ? 9.0 : 7.0
        let i0b = SincResampler.besselI0(beta)
        for p in 0...phases {
            let frac = Double(p) / Double(phases)
            for t in 0..<taps {
                // Tap t multiplies input sample (center + t - halfWidth + 1).
                let x = Double(t - halfWidth + 1) - frac
                let sinc = x == 0 ? 1 : sin(Double.pi * cutoff * x) / (Double.pi * cutoff * x)
                let w = x / Double(halfWidth)
                let win = abs(w) >= 1 ? 0 : besselI0Static(beta * sqrt(1 - w * w)) / i0b
                table[p * taps + t] = Float(cutoff * sinc * win)
            }
        }
        history = [Float](repeating: 0, count: halfWidth)
        position = Double(halfWidth)
    }

    deinit { table.deallocate() }

    /// Input samples of delay introduced by the filter (already compensated by `flush`).
    public var latency: Int { halfWidth }

    public func reset() {
        history = [Float](repeating: 0, count: halfWidth)
        position = Double(halfWidth)
    }

    private static func besselI0(_ x: Double) -> Double { besselI0Static(x) }

    /// Resamples `input`, appending results to `output`.
    public func process(_ input: UnsafeBufferPointer<Float>, output: inout [Float]) {
        history.append(contentsOf: input)
        render(into: &output)
    }

    /// Pads with silence so every input sample has produced its outputs.
    public func flush(output: inout [Float]) {
        history.append(contentsOf: repeatElement(0, count: halfWidth + 1))
        render(into: &output)
    }

    private func render(into output: inout [Float]) {
        let step = 1 / ratio
        let available = history.count
        history.withUnsafeBufferPointer { h in
            let base = h.base
            while true {
                let center = Int(position)
                let start = center - halfWidth + 1
                if start + taps > available { break }
                let frac = position - Double(center)
                let fp = frac * Double(phases)
                let p0 = Int(fp)
                let mix = Float(fp - Double(p0))
                var a: Float = 0, b: Float = 0
                vDSP_dotpr(base + start, 1, table + p0 * taps, 1, &a, vDSP_Length(taps))
                vDSP_dotpr(base + start, 1, table + (p0 + 1) * taps, 1, &b, vDSP_Length(taps))
                output.append(a + (b - a) * mix)
                position += step
            }
        }
        // Drop consumed history, keeping enough for the next kernel.
        let keepFrom = max(Int(position) - halfWidth + 1, 0)
        if keepFrom > 0 {
            history.removeFirst(min(keepFrom, history.count))
            position -= Double(keepFrom)
        }
    }

    /// Offline convenience: resample a whole buffer so output length ≈ input × ratio.
    public static func resample(_ input: [Float], ratio: Double, quality: Quality = .high) -> [Float] {
        let r = SincResampler(ratio: ratio, quality: quality)
        var out = [Float]()
        out.reserveCapacity(Int(Double(input.count) * ratio) + 64)
        input.withUnsafeBufferPointer { r.process($0, output: &out) }
        r.flush(output: &out)
        let expected = Int((Double(input.count) * ratio).rounded())
        if out.count > expected { out.removeLast(out.count - expected) }
        while out.count < expected { out.append(0) }
        return out
    }
}

@inline(__always)
private func besselI0Static(_ x: Double) -> Double {
    var sum = 1.0, term = 1.0
    let y = x * x / 4
    for k in 1..<64 {
        term *= y / Double(k * k)
        sum += term
        if term < 1e-12 * sum { break }
    }
    return sum
}
