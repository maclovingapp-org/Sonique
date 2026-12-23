import Accelerate
import Foundation

/// Noise Reduction (Audacity's `NoiseReduction.cpp`, "second greatest" discrimination):
/// spectral gating against a noise profile captured with `NoiseProfileBuilder`.
///
/// For every STFT window a bin is classified as signal when the second-greatest power of
/// that bin over the five windows centred on it exceeds the profile mean × sensitivity.
/// Noise bins are attenuated by "Noise reduction (dB)"; the gains are smoothed in time
/// (20 ms attack propagated backwards, 100 ms release forwards) and geometrically across
/// ± "Frequency smoothing" bins. "Residue" outputs what would have been removed.
///
/// Built on `STFTProcessor`: windows are held in a short history queue and each callback
/// writes back the spectrum of the oldest queued window, so the output is delayed by
/// (history − 1) hops; that delay is trimmed here so output aligns with input.
public final class NoiseReductionProcessor: OfflineProcessor {
    static let specs: [ParamSpec] = [
        ParamSpec("noiseReduction", "Noise reduction", .number(min: 0, max: 48, default: 12, unit: .decibels)),
        ParamSpec("sensitivity", "Sensitivity", .number(min: 0, max: 24, default: 6),
                  help: "How far above the noise profile a bin must rise to count as signal (dB)."),
        ParamSpec("frequencySmoothing", "Frequency smoothing (bands)", .integer(min: 0, max: 12, default: 3)),
        ParamSpec("mode", "Noise", .choice(options: ["Reduce", "Residue"], default: 0)),
    ]

    static let attackSeconds = 0.02
    static let releaseSeconds = 0.10
    static let windowsToExamine = 5
    static let center = 2

    private let p: EffectParameters
    private var stft: STFTProcessor?
    private var inner = AudioOutput(channelCount: 1)
    private var channels = 1
    private var bins = 0
    private var history = 0
    private var thresholds: [Float] = []
    private var bandLow = 0, bandHigh = 0
    private var atten: Float = 1
    private var oneBlockAttack: Float = 1
    private var oneBlockRelease: Float = 1
    private var smoothing = 0
    private var residue = false
    // Queue storage: [channel][slot][bin].
    private var qRe: [Float] = [], qIm: [Float] = [], qPower: [Float] = [], qGain: [Float] = []
    private var frameCounter = 0
    private var scratch: [Float] = [], prefix: [Float] = []
    private var toDrop = 0
    private var queueDelay = 0
    private var framesIn: Int64 = 0
    private var framesOut: Int64 = 0

    public init(parameters: EffectParameters) {
        p = parameters.normalized(for: NoiseReductionProcessor.specs)
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        guard let profile = context.noiseProfile, !profile.meanPower.isEmpty else { throw DynamicsKit.EffectError.missingNoiseProfile }
        let fftSize = profile.fftSize >= 256 && profile.fftSize <= 16_384 && profile.fftSize & (profile.fftSize - 1) == 0 ? profile.fftSize : 2048
        channels = max(format.channelCount, 1)
        let s = STFTProcessor(fftSize: fftSize, overlap: 4, channelCount: channels, sampleRate: format.sampleRate)
        stft = s
        inner = AudioOutput(channelCount: channels)
        bins = fftSize / 2 + 1
        let hop = s.hopSize
        let attackBlocks = 1 + Int(NoiseReductionProcessor.attackSeconds * format.sampleRate / Double(hop))
        let releaseBlocks = 1 + Int(NoiseReductionProcessor.releaseSeconds * format.sampleRate / Double(hop))
        history = max(NoiseReductionProcessor.windowsToExamine, NoiseReductionProcessor.center + attackBlocks)
        let gainDB = -p.number("noiseReduction", 12)
        atten = Float(Decibels.toLinear(gainDB))
        oneBlockAttack = Float(Decibels.toLinear(gainDB / Double(attackBlocks)))
        oneBlockRelease = Float(Decibels.toLinear(gainDB / Double(releaseBlocks)))
        smoothing = p.int("frequencySmoothing", 3)
        residue = p.int("mode") == 1
        // Profile means mapped onto this rate's bins, times the sensitivity factor.
        let sensitivity = Float(pow(10, p.number("sensitivity", 6) / 10))
        let ratio = format.sampleRate / max(profile.sampleRate, 1)
        if ratio != 1 {
            DynamicsKit.logger.info("Noise profile captured at \(profile.sampleRate) Hz applied at \(format.sampleRate) Hz; bins remapped")
        }
        thresholds = (0..<bins).map { k -> Float in
            let x = min(Double(k) * ratio, Double(profile.meanPower.count - 1))
            let i = Int(x), f = Float(x - Double(i))
            let a = profile.meanPower[i], b = profile.meanPower[min(i + 1, profile.meanPower.count - 1)]
            return (a + (b - a) * f) * sensitivity
        }
        if let range = context.spectralRange {
            bandLow = min(max(Int((range.lowerBound * Double(fftSize) / format.sampleRate).rounded(.down)), 0), bins)
            bandHigh = min(max(Int((range.upperBound * Double(fftSize) / format.sampleRate).rounded(.up)) + 1, bandLow), bins)
        } else {
            bandLow = 0
            bandHigh = bins
        }
        let total = channels * history * bins
        qRe = Array(repeating: 0, count: total)
        qIm = Array(repeating: 0, count: total)
        qPower = Array(repeating: 0, count: total)
        qGain = (0..<total).map { i in let k = i % bins; return k >= bandLow && k < bandHigh ? atten : 1 }
        scratch = Array(repeating: 0, count: bins)
        prefix = Array(repeating: 0, count: bins + 1)
        frameCounter = 0
        queueDelay = (history - 1) * hop
        toDrop = queueDelay
        framesIn = 0
        framesOut = 0
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        guard let stft else { return }
        let spi = DynamicsKit.signposter.beginInterval("NoiseReduction.chunk")
        defer { DynamicsKit.signposter.endInterval("NoiseReduction.chunk", spi) }
        framesIn += Int64(chunk.frameCount)
        stft.process(chunk, into: &inner) { reduce($0) }
        drain(into: &output)
    }

    public func finish(into output: inout AudioOutput) throws {
        guard let stft else { return }
        let pad = [Float](repeating: 0, count: max(queueDelay, 1))
        if queueDelay > 0 {
            pad.withUnsafeBufferPointer { z in
                let chunk = AudioChunk(channels: Array(repeating: z, count: channels), frameCount: z.count, startFrame: framesIn)
                stft.process(chunk, into: &inner) { reduce($0) }
            }
        }
        stft.finish(into: &inner) { reduce($0) }
        drain(into: &output)
    }

    private func drain(into output: inout AudioOutput) {
        var available = inner.frameCount
        if toDrop > 0 {
            let d = min(toDrop, available)
            _ = inner.drain(upTo: d)
            toDrop -= d
            available -= d
        }
        let n = Int(min(Int64(available), framesIn - framesOut))
        guard n > 0 else {
            _ = inner.drain(upTo: available)
            return
        }
        let block = inner.drain(upTo: n)
        for c in 0..<min(output.channelCount, block.count) { output.append(channel: c, block[c]) }
        framesOut += Int64(n)
    }

    /// One STFT callback: queue the new window, classify the centre one, propagate
    /// attack/release, and resynthesize the oldest window with its final gains.
    private func reduce(_ frame: SpectralFrame) {
        let h = history, nb = bins
        let newest = frameCounter % h
        func slot(_ age: Int) -> Int { ((frameCounter - age) % h + h) % h }
        qRe.withUnsafeMutableBufferPointer { re in
        qIm.withUnsafeMutableBufferPointer { im in
        qPower.withUnsafeMutableBufferPointer { pw in
        qGain.withUnsafeMutableBufferPointer { gn in
        thresholds.withUnsafeBufferPointer { thr in
            for c in 0..<channels {
                let base = c * h * nb
                let n0 = base + newest * nb
                (re.base + n0).update(from: frame.real[c], count: nb)
                (im.base + n0).update(from: frame.imag[c], count: nb)
                frame.power(channel: c, into: pw.base + n0)
                for k in 0..<nb { gn[n0 + k] = k >= bandLow && k < bandHigh ? atten : 1 }
                // Classify the centre window from the second-greatest power of 5 windows.
                let centre = base + slot(NoiseReductionProcessor.center) * nb
                var rows = (0, 0, 0, 0, 0)
                rows.0 = base + slot(0) * nb; rows.1 = base + slot(1) * nb; rows.2 = base + slot(2) * nb
                rows.3 = base + slot(3) * nb; rows.4 = base + slot(4) * nb
                for k in bandLow..<bandHigh {
                    let v0 = pw[rows.0 + k], v1 = pw[rows.1 + k], v2 = pw[rows.2 + k], v3 = pw[rows.3 + k], v4 = pw[rows.4 + k]
                    var first = max(v0, v1), second = min(v0, v1)
                    if v2 > second { if v2 > first { second = first; first = v2 } else { second = v2 } }
                    if v3 > second { if v3 > first { second = first; first = v3 } else { second = v3 } }
                    if v4 > second { second = min(v4, first) }
                    gn[centre + k] = second > thr[k] ? 1 : atten
                }
                // Release: the centre may not drop faster than the release rate.
                if h > NoiseReductionProcessor.center + 1 {
                    let older = base + slot(NoiseReductionProcessor.center + 1) * nb
                    for k in bandLow..<bandHigh {
                        gn[centre + k] = max(gn[centre + k], max(atten, gn[older + k] * oneBlockRelease))
                    }
                }
                // Attack: raise older (not yet output) windows ahead of a rise.
                for age in (NoiseReductionProcessor.center + 1)..<h {
                    let newer = base + slot(age - 1) * nb, this = base + slot(age) * nb
                    var changed = false
                    for k in bandLow..<bandHigh {
                        let minimum = max(atten, gn[newer + k] * oneBlockAttack)
                        if gn[this + k] < minimum {
                            gn[this + k] = minimum
                            changed = true
                        }
                    }
                    if !changed { break }
                }
                // Output the oldest window.
                let oldest = base + slot(h - 1) * nb
                scratch.withMutableBase { g in
                    g.update(from: gn.base + oldest, count: nb)
                    smooth(g)
                    if residue { var m: Float = -1; vDSP_vsadd(g, 1, &m, g, 1, vDSP_Length(nb)) }
                    vDSP_vmul(re.base + oldest, 1, g, 1, frame.real[c], 1, vDSP_Length(nb))
                    vDSP_vmul(im.base + oldest, 1, g, 1, frame.imag[c], 1, vDSP_Length(nb))
                }
            }
        }}}}}
        frameCounter += 1
    }

    /// Geometric mean of the gains over ± `smoothing` bins (average of logs).
    private func smooth(_ g: UnsafeMutablePointer<Float>) {
        guard smoothing > 0 else { return }
        let nb = bins
        var n32 = Int32(nb)
        vvlogf(g, g, &n32)
        prefix.withMutableBase { pre in
            pre[0] = 0
            for k in 0..<nb { pre[k + 1] = pre[k] + g[k] }
            for k in 0..<nb {
                let j0 = max(0, k - smoothing), j1 = min(nb - 1, k + smoothing)
                g[k] = (pre[j1 + 1] - pre[j0]) / Float(j1 - j0 + 1)
            }
        }
        vvexpf(g, g, &n32)
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.noiseReduction",
        name: "Noise Reduction",
        category: .noiseRepair,
        summary: "Removes steady background noise using a profile taken from a noise-only selection.",
        params: specs,
        factoryPresets: [
            EffectPreset("Default", numbers: ["noiseReduction": 12, "sensitivity": 6, "frequencySmoothing": 3, "mode": 0]),
            EffectPreset("Gentle", numbers: ["noiseReduction": 6, "sensitivity": 4, "frequencySmoothing": 3, "mode": 0]),
            EffectPreset("Strong", numbers: ["noiseReduction": 24, "sensitivity": 8, "frequencySmoothing": 5, "mode": 0]),
            EffectPreset("Listen to Residue", numbers: ["noiseReduction": 12, "sensitivity": 6, "frequencySmoothing": 3, "mode": 1]),
        ],
        requiresNoiseProfile: true,
        offline: { NoiseReductionProcessor(parameters: $0) }
    )
}
