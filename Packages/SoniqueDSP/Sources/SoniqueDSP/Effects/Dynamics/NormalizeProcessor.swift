import Accelerate
import Foundation

/// Normalize (Audacity's `Normalize.cpp`): optional DC-offset removal and peak normalization,
/// jointly or per channel. Two passes: measure mean and extremes, then offset and scale.
public final class NormalizeProcessor: OfflineProcessor {
    static let specs: [ParamSpec] = [
        ParamSpec("removeDC", "Remove DC offset (center on 0.0 vertically)", .toggle(default: true)),
        ParamSpec("applyVolume", "Normalize peak amplitude to", .toggle(default: true)),
        ParamSpec("peakLevel", "Peak amplitude", .number(min: -145, max: 0, default: -1, unit: .decibels)),
        ParamSpec("stereoIndependent", "Normalize stereo channels independently", .toggle(default: false)),
    ]

    private let removeDC: Bool
    private let applyVolume: Bool
    private let peakLevel: Double
    private let independent: Bool
    private var sums: [Double] = []
    private var minima: [Float] = []
    private var maxima: [Float] = []
    private var counts: [Int64] = []
    private var offsets: [Float] = []
    private var gains: [Float] = []
    private var resolved = false

    public init(parameters: EffectParameters) {
        let p = parameters.normalized(for: NormalizeProcessor.specs)
        removeDC = p.bool("removeDC")
        applyVolume = p.bool("applyVolume")
        peakLevel = p.number("peakLevel", -1)
        independent = p.bool("stereoIndependent")
    }

    public var needsAnalysisPass: Bool { true }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        let n = max(format.channelCount, 1)
        sums = Array(repeating: 0, count: n)
        minima = Array(repeating: .greatestFiniteMagnitude, count: n)
        maxima = Array(repeating: -.greatestFiniteMagnitude, count: n)
        counts = Array(repeating: 0, count: n)
        offsets = Array(repeating: 0, count: n)
        gains = Array(repeating: 1, count: n)
        resolved = false
    }

    public func analyze(_ chunk: AudioChunk) throws {
        let n = vDSP_Length(chunk.frameCount)
        guard n > 0 else { return }
        for c in 0..<min(chunk.channels.count, sums.count) {
            let p = chunk.channels[c].base
            var s: Float = 0, lo: Float = 0, hi: Float = 0
            vDSP_sve(p, 1, &s, n)
            vDSP_minv(p, 1, &lo, n)
            vDSP_maxv(p, 1, &hi, n)
            sums[c] += Double(s)
            minima[c] = min(minima[c], lo)
            maxima[c] = max(maxima[c], hi)
            counts[c] += Int64(n)
        }
    }

    /// Resolves per-channel DC offsets and gains once the analysis pass is complete.
    private func resolve() {
        resolved = true
        var peaks = [Float](repeating: 0, count: sums.count)
        for c in sums.indices where counts[c] > 0 {
            let dc = removeDC ? Float(sums[c] / Double(counts[c])) : 0
            offsets[c] = dc
            peaks[c] = max(maxima[c] - dc, dc - minima[c], 0)
        }
        guard applyVolume else { return }
        let target = Float(Decibels.toLinear(peakLevel))
        let joint = peaks.max() ?? 0
        for c in sums.indices {
            let pk = independent ? peaks[c] : joint
            gains[c] = pk > 0 ? target / pk : 1
        }
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        if !resolved { resolve() }
        DynamicsKit.appendCopy(chunk, into: &output) { c, buf, n in
            let ch = min(c, gains.count - 1)
            if offsets[ch] != 0 { VectorOps.add(buf, n, -offsets[ch]) }
            if gains[ch] != 1 { VectorOps.scale(buf, n, by: gains[ch]) }
        }
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.normalize",
        name: "Normalize",
        category: .volumeCompression,
        summary: "Removes DC offset and scales so the loudest peak hits a set level.",
        params: specs,
        factoryPresets: [
            EffectPreset("Peak −1 dB", numbers: ["removeDC": 1, "applyVolume": 1, "peakLevel": -1, "stereoIndependent": 0]),
            EffectPreset("Peak 0 dB", numbers: ["removeDC": 1, "applyVolume": 1, "peakLevel": 0, "stereoIndependent": 0]),
            EffectPreset("Peak −3 dB", numbers: ["removeDC": 1, "applyVolume": 1, "peakLevel": -3, "stereoIndependent": 0]),
            EffectPreset("Remove DC Only", numbers: ["removeDC": 1, "applyVolume": 0, "peakLevel": -1, "stereoIndependent": 0]),
        ],
        offline: { NormalizeProcessor(parameters: $0) }
    )
}
