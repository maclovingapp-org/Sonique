import Accelerate
import Foundation

/// The stage that turns timeline-rate audio into output audio at a playback speed
/// (play-at-speed, scrubbing, the time track).
///
/// The default is `VarispeedProcessor` (resampling: pitch follows speed). A pitch-preserving
/// stretcher (e.g. the DSP team's `TimeStretcher`) can be plugged in by conforming to this
/// protocol and passing it to `AudioEngine.speedProcessor`. Called on the audio thread:
/// implementations must not allocate, lock or log in `inputFramesRequired`/`process`.
public protocol PlaybackSpeedProcessor: AnyObject, Sendable {
    /// Called off the audio thread before use.
    func prepare(sampleRate: Double, maximumOutputFrames: Int, channelCount: Int)
    /// Clears history (called when playback jumps or direction changes).
    func reset()
    /// Input frames the next `process` call must be given to produce `outputFrames` at `speed`.
    func inputFramesRequired(outputFrames: Int, speed: Double) -> Int
    /// Consumes exactly `inputFrames` and writes exactly `outputFrames` frames per channel.
    func process(input: UnsafePointer<UnsafeMutablePointer<Float>>, inputFrames: Int, output: UnsafePointer<UnsafeMutablePointer<Float>>, outputFrames: Int, channelCount: Int, speed: Double)
    /// Input frames received but not yet reached by the output (for the playhead display).
    var inputLookahead: Double { get }
    /// Largest supported speed factor.
    var maximumSpeed: Double { get }
}

/// Real-time varispeed: a Kaiser-windowed sinc interpolator with the same kernel design as
/// `SincResampler` (realtime quality: 8 zero crossings, 256 phases, linear interpolation
/// between phases), but pull-driven and fully preallocated so it can run in the render
/// callback. A separate kernel table per speed band lowers the anti-alias cutoff as the
/// speed rises (up to 4×).
public final class VarispeedProcessor: PlaybackSpeedProcessor, @unchecked Sendable {
    private struct Table {
        let band: Double
        let halfWidth: Int
        let taps: Int
        let coefficients: UnsafeMutablePointer<Float>
    }

    private static let zeroCrossings = 8
    private static let phases = 256
    private static let bands: [Double] = [1, 1.5, 2.25, 3, 4]

    private let tables: UnsafeMutablePointer<Table>
    private let tableCount: Int
    private let maxHalfWidth: Int
    private var history: UnsafeMutablePointer<Float>?
    private var historyCapacity = 0
    private var channels = 0
    private var available = 0
    private var position: Double = 0

    public let maximumSpeed: Double = 4

    public init() {
        tableCount = VarispeedProcessor.bands.count
        tables = .allocate(capacity: tableCount)
        var maxHW = 0
        for (i, band) in VarispeedProcessor.bands.enumerated() {
            let cutoff = 0.95 / band
            let hw = Int((Double(VarispeedProcessor.zeroCrossings) / cutoff).rounded(.up))
            let taps = 2 * hw
            let phases = VarispeedProcessor.phases
            let coeffs = UnsafeMutablePointer<Float>.allocate(capacity: (phases + 1) * taps)
            let beta = 7.0
            let i0b = besselI0(beta)
            for p in 0...phases {
                let frac = Double(p) / Double(phases)
                for t in RTRange(0, taps) {
                    let x = Double(t - hw + 1) - frac
                    let sinc = x == 0 ? 1 : sin(Double.pi * cutoff * x) / (Double.pi * cutoff * x)
                    let w = x / Double(hw)
                    let win = abs(w) >= 1 ? 0 : besselI0(beta * (1 - w * w).squareRoot()) / i0b
                    coeffs[p * taps + t] = Float(cutoff * sinc * win)
                }
            }
            (tables + i).initialize(to: Table(band: band, halfWidth: hw, taps: taps, coefficients: coeffs))
            maxHW = max(maxHW, hw)
        }
        maxHalfWidth = maxHW
    }

    deinit {
        for i in RTRange(0, tableCount) { tables[i].coefficients.deallocate() }
        tables.deallocate()
        history?.deallocate()
    }

    public func prepare(sampleRate: Double, maximumOutputFrames: Int, channelCount: Int) {
        history?.deallocate()
        channels = max(1, channelCount)
        historyCapacity = Int((Double(maximumOutputFrames) * maximumSpeed).rounded(.up)) + 4 * maxHalfWidth + 16
        let h = UnsafeMutablePointer<Float>.allocate(capacity: historyCapacity * channels)
        h.initialize(repeating: 0, count: historyCapacity * channels)
        history = h
        reset()
    }

    public func reset() {
        guard let h = history else { return }
        h.update(repeating: 0, count: historyCapacity * channels)
        available = maxHalfWidth
        position = Double(maxHalfWidth)
    }

    public var inputLookahead: Double { Double(available) - position }

    @inline(__always) private func table(for speed: Double) -> UnsafeMutablePointer<Table> {
        var i = 0
        while i < tableCount - 1 && tables[i].band < speed { i += 1 }
        return tables + i
    }

    public func inputFramesRequired(outputFrames n: Int, speed: Double) -> Int {
        guard n > 0 else { return 0 }
        let s = min(max(speed, 0), maximumSpeed)
        let hw = table(for: s).pointee.halfWidth
        let last = position + Double(n - 1) * s
        return max(0, Int(last) + hw + 1 - available)
    }

    public func process(input: UnsafePointer<UnsafeMutablePointer<Float>>, inputFrames: Int, output: UnsafePointer<UnsafeMutablePointer<Float>>, outputFrames n: Int, channelCount: Int, speed: Double) {
        guard let h = history else { return }
        let s = min(max(speed, 0), maximumSpeed)
        let ch = min(channelCount, channels)
        let accepted = min(inputFrames, historyCapacity - available)
        for c in RTRange(0, ch) { (h + c * historyCapacity + available).update(from: input[c], count: accepted) }
        available += accepted
        let t = table(for: s).pointee
        let phases = Double(VarispeedProcessor.phases)
        for i in RTRange(0, n) {
            let center = Int(position)
            let start = center - t.halfWidth + 1
            if start < 0 || start + t.taps > available {
                for c in RTRange(0, ch) { output[c][i] = 0 }
                position += s
                continue
            }
            let fp = (position - Double(center)) * phases
            let p0 = Int(fp)
            let mix = Float(fp - Double(p0))
            let k0 = t.coefficients + p0 * t.taps
            let k1 = k0 + t.taps
            for c in RTRange(0, ch) {
                let src = h + c * historyCapacity + start
                var a: Float = 0, b: Float = 0
                vDSP_dotpr(src, 1, k0, 1, &a, vDSP_Length(t.taps))
                vDSP_dotpr(src, 1, k1, 1, &b, vDSP_Length(t.taps))
                output[c][i] = a + (b - a) * mix
            }
            position += s
        }
        // Keep `maxHalfWidth` samples of history before the read position.
        let drop = min(max(Int(position) - maxHalfWidth, 0), available)
        if drop > 0 {
            for c in RTRange(0, ch) {
                let base = h + c * historyCapacity
                memmove(base, base + drop, (available - drop) * MemoryLayout<Float>.stride)
            }
            available -= drop
            position -= Double(drop)
        }
    }
}

@inline(__always)
private func besselI0(_ x: Double) -> Double {
    var sum = 1.0, term = 1.0
    let y = x * x / 4
    for k in RTRange(1, 64) {
        term *= y / Double(k * k)
        sum += term
        if term < 1e-12 * sum { break }
    }
    return sum
}
