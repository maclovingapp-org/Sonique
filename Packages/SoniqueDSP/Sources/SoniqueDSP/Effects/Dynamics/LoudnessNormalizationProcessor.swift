import Foundation

/// Loudness Normalization (Audacity's `LoudnessNormalization.cpp`): measures EBU R128
/// integrated loudness (or RMS) in an analysis pass, then applies one gain so the
/// selection reaches the target. Optionally the gain is capped so the true peak stays
/// below a ceiling.
public final class LoudnessNormalizationProcessor: OfflineProcessor {
    static let specs: [ParamSpec] = [
        ParamSpec("normalizeTo", "Normalize", .choice(options: ["perceived loudness", "RMS"], default: 0)),
        ParamSpec("lufsLevel", "Perceived loudness", .number(min: -145, max: 0, default: -23, unit: .lufs)),
        ParamSpec("rmsLevel", "RMS level", .number(min: -145, max: 0, default: -20, unit: .decibels)),
        ParamSpec("stereoIndependent", "Normalize stereo channels independently", .toggle(default: false)),
        ParamSpec("dualMono", "Treat mono as dual-mono (recommended)", .toggle(default: true)),
        ParamSpec("limitTruePeak", "Limit true peak", .toggle(default: false),
                  help: "Lower the gain if the true peak would exceed the ceiling."),
        ParamSpec("truePeakCeiling", "True peak ceiling", .number(min: -12, max: 0, default: -1, unit: .decibels)),
    ]

    private let parameters: EffectParameters
    private var meters: [LoudnessMeter] = []
    private var sumSquares: [Double] = []
    private var frames: Int64 = 0
    private var gains: [Float] = []
    private var resolved = false
    private var channelCount = 1

    public init(parameters: EffectParameters) {
        self.parameters = parameters.normalized(for: LoudnessNormalizationProcessor.specs)
    }

    public var needsAnalysisPass: Bool { true }

    /// Gains (dB) applied per channel, available once processing has started.
    public private(set) var appliedGainsDB: [Double] = []

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        channelCount = max(format.channelCount, 1)
        let hours = Double(format.totalFrames) / max(format.sampleRate, 1) / 3600 + 0.01
        let independent = parameters.bool("stereoIndependent") && channelCount > 1
        let dual = parameters.bool("dualMono")
        if independent {
            meters = (0..<channelCount).map { _ in LoudnessMeter(sampleRate: format.sampleRate, channelCount: 1, dualMono: dual, historyHours: hours) }
        } else {
            meters = [LoudnessMeter(sampleRate: format.sampleRate, channelCount: channelCount, dualMono: dual && channelCount == 1, historyHours: hours)]
        }
        sumSquares = Array(repeating: 0, count: channelCount)
        frames = 0
        gains = Array(repeating: 1, count: channelCount)
        resolved = false
    }

    public func analyze(_ chunk: AudioChunk) throws {
        guard chunk.frameCount > 0, !chunk.channels.isEmpty else { return }
        let ptrs = (0..<channelCount).map { chunk.channels[min($0, chunk.channels.count - 1)].base }
        if meters.count == 1 {
            meters[0].process(ptrs, frameCount: chunk.frameCount)
        } else {
            for (c, m) in meters.enumerated() { m.process([ptrs[c]], frameCount: chunk.frameCount) }
        }
        for c in 0..<channelCount { sumSquares[c] += Double(VectorOps.sumOfSquares(ptrs[c], chunk.frameCount)) }
        frames += Int64(chunk.frameCount)
    }

    private func resolve() {
        resolved = true
        let state = DynamicsKit.signposter.beginInterval("Loudness gain")
        defer { DynamicsKit.signposter.endInterval("Loudness gain", state) }
        let useRMS = parameters.int("normalizeTo") == 1
        let independent = meters.count > 1
        let groups: [[Int]] = independent ? (0..<channelCount).map { [$0] } : [Array(0..<channelCount)]
        appliedGainsDB = Array(repeating: 0, count: channelCount)
        for (gi, group) in groups.enumerated() {
            var gainDB: Double
            if useRMS {
                let energy = group.reduce(0) { $0 + sumSquares[$1] } / Double(max(frames, 1) * Int64(group.count))
                let level = Decibels.fromPower(energy)
                gainDB = level.isFinite ? parameters.number("rmsLevel") - level : 0
            } else {
                let lufs = meters[gi].integrated
                gainDB = lufs.isFinite ? parameters.number("lufsLevel") - lufs : 0
            }
            if parameters.bool("limitTruePeak") {
                let tp = meters[gi].truePeakDB
                let ceiling = parameters.number("truePeakCeiling")
                if tp.isFinite, tp + gainDB > ceiling { gainDB = ceiling - tp }
            }
            for c in group {
                appliedGainsDB[c] = gainDB
                gains[c] = Float(pow(10, gainDB / 20))
            }
        }
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        if !resolved { resolve() }
        DynamicsKit.appendCopy(chunk, into: &output) { c, buf, n in
            let g = gains[min(c, gains.count - 1)]
            if g != 1 { VectorOps.scale(buf, n, by: g) }
        }
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.loudnessNormalization",
        name: "Loudness Normalization",
        category: .volumeCompression,
        summary: "Sets the integrated loudness (EBU R128 LUFS) or RMS level of the selection.",
        params: specs,
        factoryPresets: [
            EffectPreset("EBU R128 Broadcast (−23 LUFS)", numbers: ["normalizeTo": 0, "lufsLevel": -23, "limitTruePeak": 1, "truePeakCeiling": -1]),
            EffectPreset("ATSC A/85 (−24 LUFS)", numbers: ["normalizeTo": 0, "lufsLevel": -24, "limitTruePeak": 1, "truePeakCeiling": -2]),
            EffectPreset("Podcast (−16 LUFS)", numbers: ["normalizeTo": 0, "lufsLevel": -16, "limitTruePeak": 1, "truePeakCeiling": -1]),
            EffectPreset("Streaming Music (−14 LUFS)", numbers: ["normalizeTo": 0, "lufsLevel": -14, "limitTruePeak": 1, "truePeakCeiling": -1]),
            EffectPreset("Audiobook (−20 dB RMS)", numbers: ["normalizeTo": 1, "rmsLevel": -20, "limitTruePeak": 1, "truePeakCeiling": -3]),
        ],
        offline: { LoudnessNormalizationProcessor(parameters: $0) }
    )
}
