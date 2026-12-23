import Foundation

/// The three "Spectral Edit" Nyquist tools from Audacity, as biquad filters whose design comes
/// from the spectral selection. Like the originals, the filtered signal is crossfaded in and
/// out over 10 ms at the selection edges (wet = env · filtered + (1 − env) · dry).
///
/// A bound is "missing" when the low edge is ≤ 0 Hz or the high edge is at/above Nyquist.
public final class SpectralEditFilter: OfflineProcessor {
    public enum Tool: Sendable {
        /// Both bounds → notch at the geometric centre with Q = fc / bandwidth; only the high
        /// bound → high-pass at it (removes the selected low band); only the low bound →
        /// low-pass at it (removes the selected high band).
        case multiTool
        /// Peaking EQ at the geometric centre, width = half the selection's octave span.
        case parametricEQ(gainDB: Double)
        /// Only the high bound → low shelf; only the low bound → high shelf; both → the band
        /// between them boosted/cut by `gainDB` (mid shelf).
        case shelves(gainDB: Double)
    }

    private let tool: Tool
    private var sections: [BiquadCoefficients] = []
    private var outputScale = 1.0
    private var states: [[BiquadState]] = []
    private var totalFrames: Int64 = 0
    private var fadeIn = 0
    private var fadeOutStart = 0
    /// Filtering replaces the whole signal (Multi Tool with no usable bound → silence).
    private var mute = false
    private var bypass = true
    private var scratch: [Float] = []

    public init(tool: Tool) { self.tool = tool }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        totalFrames = format.totalFrames
        let tn = Int(format.totalFrames)
        let transition = Int(0.01 * format.sampleRate)
        fadeIn = min(transition, tn / 2)
        fadeOutStart = max(tn - transition, tn / 2)
        design(range: context.spectralRange, sampleRate: format.sampleRate)
        states = Array(repeating: Array(repeating: BiquadState(), count: sections.count), count: max(format.channelCount, 1))
    }

    private func design(range: ClosedRange<Double>?, sampleRate sr: Double) {
        sections = []
        outputScale = 1
        mute = false
        bypass = true
        guard let range else { return }
        let nyquist = sr / 2
        let f0: Double? = range.lowerBound > 0 && range.lowerBound < nyquist ? range.lowerBound : nil
        let f1: Double? = range.upperBound > 0 && range.upperBound < nyquist ? range.upperBound : nil
        switch tool {
        case .multiTool:
            if let f0, let f1 {
                guard f1 > f0 else { return }
                let fc = (f0 * f1).squareRoot()
                sections = [.design(.notch, frequency: fc, sampleRate: sr, q: fc / (f1 - f0))]
            } else if let f1 {
                sections = [.design(.highPass, frequency: f1, sampleRate: sr)]
            } else if let f0 {
                sections = [.design(.lowPass, frequency: f0, sampleRate: sr)]
            } else if range.lowerBound <= 0 && range.upperBound >= nyquist {
                mute = true
            } else {
                return
            }
        case let .parametricEQ(gain):
            guard gain != 0, let f0, let f1, f1 > f0 else { return }
            let fc = (f0 * f1).squareRoot()
            let octaves = log2(f1 / f0) / 2
            let q = 1 / (2 * sinh(log(2) / 2 * octaves))
            sections = [.design(.peaking, frequency: fc, sampleRate: sr, q: q, gainDB: gain)]
        case let .shelves(gain):
            guard gain != 0 else { return }
            if let f0, let f1 {
                guard f1 > f0 else { return }
                sections = [.design(.lowShelf, frequency: f0, sampleRate: sr, q: 1, gainDB: -gain),
                            .design(.highShelf, frequency: f1, sampleRate: sr, q: 1, gainDB: -gain)]
                outputScale = Decibels.toLinear(gain)
            } else if let f1 {
                sections = [.design(.lowShelf, frequency: f1, sampleRate: sr, q: 1, gainDB: gain)]
            } else if let f0 {
                sections = [.design(.highShelf, frequency: f0, sampleRate: sr, q: 1, gainDB: gain)]
            } else {
                return
            }
        }
        bypass = false
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        guard !bypass else {
            output.append(chunk)
            return
        }
        let n = chunk.frameCount
        let start = Int(chunk.startFrame)
        if scratch.count < n { scratch = [Float](repeating: 0, count: n) }
        for c in 0..<states.count {
            let src = chunk.channels[min(c, chunk.channels.count - 1)]
            scratch.withMutableBase { w in
                w.update(from: src.base, count: n)
                if mute {
                    w.update(repeating: 0, count: n)
                } else {
                    for s in 0..<sections.count { states[c][s].process(w, count: n, sections[s]) }
                    if outputScale != 1 { VectorOps.scale(w, n, by: Float(outputScale)) }
                }
                for i in 0..<n {
                    let e = envelope(start + i)
                    w[i] = e * w[i] + (1 - e) * src[i]
                }
            }
            scratch.withUnsafeBufferPointer { output.append(channel: c, UnsafeBufferPointer(rebasing: $0[0..<n])) }
        }
    }

    /// Nyquist `snd-pwl` envelope (0 → 1 over 10 ms, 1 → 0 over the last 10 ms).
    @inline(__always)
    private func envelope(_ i: Int) -> Float {
        let tn = Int(totalFrames)
        if i < fadeIn { return Float(i) / Float(max(fadeIn, 1)) }
        if i >= fadeOutStart { return Float(tn - i) / Float(max(tn - fadeOutStart, 1)) }
        return 1
    }
}
