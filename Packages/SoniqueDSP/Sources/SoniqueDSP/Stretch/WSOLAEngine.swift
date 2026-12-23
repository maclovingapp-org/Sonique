import Accelerate
import Foundation

/// Waveform-similarity overlap-add (Verhelst & Roelands 1993) for speech.
///
/// 30 ms Hann frames at 50 % overlap; each analysis frame is shifted by up to ±12 ms from its
/// nominal position so that it best continues the previously copied frame (normalised
/// cross-correlation against the "natural progression", computed with `vDSP_conv` on the
/// channel average). The same shift is used for every channel, so stereo stays coherent.
final class WSOLAEngine: StretchEngine {
    var ratio: Double
    private let frameLength: Int
    private let hop: Int
    private let tolerance: Int
    private let channelCount: Int
    private let window: [Float]
    private let history: CreativeKit.InputHistory
    private let ola: CreativeKit.OverlapAdder
    private var analysisCenter = 0.0
    private var synthesisCenter = 0
    private var previousChosen: Int?
    private var frame: [Float]
    private var template: [Float]
    private var search: [Float]
    private var scratch: [Float]
    private var correlation: [Float]
    private var squares: [Float]

    init(channelCount: Int, sampleRate: Double, ratio: Double) {
        self.ratio = ratio
        self.channelCount = max(channelCount, 1)
        hop = max(Int((sampleRate * 0.015).rounded()), 32)
        frameLength = 2 * hop
        tolerance = max(Int((sampleRate * 0.012).rounded()), 16)
        window = WindowFunction.hann.make(size: frameLength)
        history = CreativeKit.InputHistory(channelCount: self.channelCount)
        ola = CreativeKit.OverlapAdder(channelCount: self.channelCount, firstFrame: 0, gain: 1)
        frame = [Float](repeating: 0, count: frameLength)
        template = frame
        search = [Float](repeating: 0, count: frameLength + 2 * tolerance)
        scratch = search
        squares = search
        correlation = [Float](repeating: 0, count: 2 * tolerance + 1)
    }

    func push(_ input: [UnsafeBufferPointer<Float>], count: Int) {
        history.append(input, count: count)
    }

    func run(into out: inout [[Float]]) {
        let half = frameLength / 2
        while true {
            let nominal = Int(analysisCenter.rounded())
            let continuation = (previousChosen ?? nominal) + hop
            let needed = max(nominal + tolerance, continuation) + half
            guard history.isAvailable(through: needed) else { break }
            if history.ended && nominal - half >= history.total { break }
            let chosen = previousChosen.map { bestAlignment(nominal: nominal, continuation: $0 + hop) } ?? nominal
            addFrame(center: chosen)
            ola.emit(upTo: synthesisCenter + hop - half, into: &out)
            previousChosen = chosen
            synthesisCenter += hop
            analysisCenter += Double(hop) / max(ratio, 1e-3)
            let next = Int(analysisCenter.rounded())
            history.discard(before: min(next - tolerance, chosen + hop) - half - 2)
        }
    }

    func finish(into out: inout [[Float]]) {
        history.ended = true
        run(into: &out)
        ola.emit(upTo: ola.writtenEnd, into: &out)
    }

    private func addFrame(center: Int) {
        let start = center - frameLength / 2
        let outStart = synthesisCenter - frameLength / 2
        for c in 0..<channelCount {
            frame.withMutableBase { f in
                history.read(channel: c, from: start, count: frameLength, into: f)
                window.withBase { vDSP_vmul(f, 1, $0, 1, f, 1, vDSP_Length(frameLength)) }
                ola.add(channel: c, at: outStart, f, count: frameLength)
            }
        }
    }

    /// Center (absolute input frame) within ±tolerance of `nominal` whose frame best matches
    /// the natural continuation of the previous frame.
    private func bestAlignment(nominal: Int, continuation: Int) -> Int {
        let half = frameLength / 2
        let span = frameLength + 2 * tolerance
        let lags = 2 * tolerance + 1
        template.withMutableBase { t in
            scratch.withMutableBase { s in history.readMono(from: continuation - half, count: frameLength, into: t, scratch: s) }
        }
        search.withMutableBase { t in
            scratch.withMutableBase { s in history.readMono(from: nominal - tolerance - half, count: span, into: t, scratch: s) }
        }
        let templateEnergy = VectorOps.sumOfSquares(template, frameLength)
        guard templateEnergy > 1e-9 else { return nominal }
        correlation.withMutableBase { corr in
            search.withBase { s in template.withBase { t in vDSP_conv(s, 1, t, 1, corr, 1, vDSP_Length(lags), vDSP_Length(frameLength)) } }
        }
        vDSP_vsq(search, 1, &squares, 1, vDSP_Length(span))
        // Sliding energy of each candidate window.
        var energy = 0.0
        for i in 0..<frameLength { energy += Double(squares[i]) }
        var best = tolerance
        var bestScore = -Double.infinity
        for d in 0..<lags {
            if d > 0 { energy += Double(squares[d + frameLength - 1]) - Double(squares[d - 1]) }
            let score = Double(correlation[d]) / (max(energy, 0) + 1e-9).squareRoot()
            // Prefer the smallest shift among (near-)equal candidates.
            if score > bestScore + 1e-7 || (abs(score - bestScore) <= 1e-7 && abs(d - tolerance) < abs(best - tolerance)) {
                bestScore = score
                best = d
            }
        }
        return nominal + best - tolerance
    }
}
