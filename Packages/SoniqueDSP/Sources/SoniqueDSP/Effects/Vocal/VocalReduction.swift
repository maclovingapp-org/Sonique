import Accelerate
import Foundation

/// Vocal Reduction and Isolation (Audacity semantics, STFT implementation).
///
/// Per FFT bin the centre-panned component is estimated from the inter-channel similarity
/// `c = 2·Re(L·R̄) / (|L|² + |R|²)` (1 for identical channels, 0 for hard-panned or
/// out-of-phase content), shaped by Strength (`w = c^(1/strength)`, strength 1 = the V-shaped
/// notch), and `C = w·(L + R)/2` is removed from or isolated out of each channel. "Vocals"
/// actions act only between the low and high cut; "Center" actions act on the whole spectrum.
/// "…: to mono" actions are the classic L − R subtraction written to both channels.
public final class VocalReduction: OfflineProcessor {
    public enum Action: Int, CaseIterable, Sendable {
        case removeVocalsToMono, removeVocals, isolateVocals, isolateVocalsInvert
        case removeCenterToMono, removeCenter, isolateCenter, isolateCenterInvert, analyze

        public static let names = [
            "Remove Vocals: to mono", "Remove Vocals", "Isolate Vocals", "Isolate Vocals and Invert",
            "Remove Center: to mono (classic)", "Remove Center", "Isolate Center", "Isolate Center and Invert", "Analyze",
        ]
    }

    private let action: Action
    private let strength: Double
    private let lowCut: Double
    private let highCut: Double
    private var stft: STFTProcessor?
    private var stereo = false
    // Analyze accumulators.
    private var sumLL = 0.0, sumRR = 0.0, sumLR = 0.0, sumL = 0.0, sumR = 0.0
    private var samples = 0

    public init(_ p: EffectParameters) {
        action = Action(rawValue: p.int("action", 1)) ?? .removeVocals
        strength = max(p.number("strength", 1), 0)
        lowCut = p.number("lowCut", 120)
        highCut = p.number("highCut", 9000)
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        stereo = format.channelCount >= 2
        sumLL = 0; sumRR = 0; sumLR = 0; sumL = 0; sumR = 0
        samples = 0
        if stereo && action != .analyze {
            let size = RealFFT.nextPowerOfTwo(max(Int(format.sampleRate / 12), 256))
            stft = STFTProcessor(fftSize: size, overlap: 4, channelCount: 2, sampleRate: format.sampleRate)
        }
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        if action == .analyze && stereo {
            let l = chunk.channels[0], r = chunk.channels[1]
            for i in 0..<chunk.frameCount {
                let a = Double(l[i]), b = Double(r[i])
                sumLL += a * a; sumRR += b * b; sumLR += a * b; sumL += a; sumR += b
            }
            samples += chunk.frameCount
        }
        guard let stft, chunk.channels.count >= 2 else {
            output.append(chunk)
            return
        }
        if chunk.channels.count == 2 {
            stft.process(chunk, into: &output) { self.separate($0) }
        } else {
            // Extra channels (surround) pass through; only the front pair is processed.
            let pair = AudioChunk(channels: Array(chunk.channels.prefix(2)), frameCount: chunk.frameCount, startFrame: chunk.startFrame)
            var front = AudioOutput(channelCount: 2)
            stft.process(pair, into: &front) { self.separate($0) }
            appendMixed(front, chunk, into: &output)
        }
    }

    private var pendingExtra: [[Float]] = []

    private func appendMixed(_ front: AudioOutput, _ chunk: AudioChunk, into output: inout AudioOutput) {
        if pendingExtra.isEmpty { pendingExtra = Array(repeating: [], count: chunk.channels.count - 2) }
        for c in 2..<chunk.channels.count { pendingExtra[c - 2].append(contentsOf: chunk.channels[c]) }
        let n = front.frameCount
        output.append(channel: 0, front.channels[0])
        output.append(channel: 1, front.channels[1])
        for c in pendingExtra.indices {
            output.append(channel: c + 2, Array(pendingExtra[c].prefix(n)))
            pendingExtra[c].removeFirst(min(n, pendingExtra[c].count))
        }
    }

    public func finish(into output: inout AudioOutput) throws {
        guard let stft else { return }
        if output.channelCount == 2 {
            stft.finish(into: &output) { self.separate($0) }
        } else {
            var front = AudioOutput(channelCount: 2)
            stft.finish(into: &front) { self.separate($0) }
            output.append(channel: 0, front.channels[0])
            output.append(channel: 1, front.channels[1])
            for c in pendingExtra.indices { output.append(channel: c + 2, pendingExtra[c]) }
            pendingExtra = []
        }
    }

    private func separate(_ frame: SpectralFrame) {
        let lr = frame.real[0], li = frame.imag[0], rr = frame.real[1], ri = frame.imag[1]
        let vocals = action == .removeVocalsToMono || action == .removeVocals || action == .isolateVocals || action == .isolateVocalsInvert
        let lo = vocals ? lowCut : 0, hi = vocals ? highCut : .infinity
        for k in 0..<frame.binCount {
            let f = frame.frequency(ofBin: k)
            let inBand = f >= lo && f <= hi
            let (aR, aI, bR, bI) = (lr[k], li[k], rr[k], ri[k])
            switch action {
            case .removeVocalsToMono, .removeCenterToMono:
                // Classic: in band L − R (halved), outside the band the mono sum.
                let s: Float = inBand ? 1 : -1
                let mR = 0.5 * (aR - s * bR), mI = 0.5 * (aI - s * bI)
                lr[k] = mR; li[k] = mI; rr[k] = mR; ri[k] = mI
            case .analyze:
                return
            default:
                let energy = aR * aR + aI * aI + bR * bR + bI * bI
                var w: Float = 0
                if inBand && energy > 1e-30 && strength > 0 {
                    let c = max(2 * (aR * bR + aI * bI) / energy, 0)
                    w = Float(pow(Double(min(c, 1)), 1 / strength))
                }
                let cR = w * 0.5 * (aR + bR), cI = w * 0.5 * (aI + bI)
                switch action {
                case .removeVocals, .removeCenter:
                    lr[k] = aR - cR; li[k] = aI - cI; rr[k] = bR - cR; ri[k] = bI - cI
                case .isolateVocals, .isolateCenter:
                    lr[k] = cR; li[k] = cI; rr[k] = cR; ri[k] = cI
                default:
                    lr[k] = -cR; li[k] = -cI; rr[k] = -cR; ri[k] = -cI
                }
            }
        }
    }

    public func report() -> AnalysisReport? {
        guard action == .analyze else { return nil }
        guard stereo, samples > 0 else {
            return AnalysisReport(title: "Vocal Reduction and Isolation", lines: [.init("Result", "Analyze requires a stereo track.")])
        }
        let n = Double(samples)
        let cov = sumLR / n - (sumL / n) * (sumR / n)
        let varL = sumLL / n - pow(sumL / n, 2), varR = sumRR / n - pow(sumR / n, 2)
        let correlation = varL > 0 && varR > 0 ? cov / (varL * varR).squareRoot() : 0
        let total = sumLL + sumRR
        let pan = total > 0 ? (sumRR - sumLL) / total : 0
        let side = abs(pan) < 0.02 ? "center" : (pan < 0 ? "left" : "right")
        let advice: String
        switch correlation {
        case 0.9...: advice = "Channels are almost identical (mono): vocal removal cannot separate them."
        case 0.3..<0.9: advice = "Good candidate for vocal reduction/isolation."
        case 0..<0.3: advice = "Channels are weakly related: expect limited separation."
        default: advice = "Channels are out of phase: try Remove Center or invert one channel first."
        }
        return AnalysisReport(title: "Vocal Reduction and Isolation", lines: [
            .init("Pan position", String(format: "%.2f (%@)", pan, side)),
            .init("Correlation", String(format: "%.1f %%", correlation * 100)),
            .init("Assessment", advice),
        ])
    }
}
