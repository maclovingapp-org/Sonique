import Foundation

/// Clip Fix (Audacity's `clipfix.ny`): finds runs of samples at or above
/// "Threshold of Clipping" × the selection's peak and redraws them from the surrounding
/// waveform, then lowers the whole selection by "Reduce amplitude" so the restored peaks
/// have headroom.
///
/// Each run is rebuilt with a least-squares cubic through up to four good samples on each
/// side; a restored sample never ends up smaller than the clipped one. Runs longer than
/// `maximumRunLength` (or touching the selection edges) are left alone. Audio streams
/// through overlapping blocks whose context is longer than any repairable run, so the
/// result does not depend on the host's chunk size.
public final class ClipFixProcessor: OfflineProcessor {
    static let coreSize = 65_536
    static let contextSize = 4096
    static let maximumRunLength = contextSize - 16
    static let supportPoints = 4

    static let specs: [ParamSpec] = [
        ParamSpec("threshold", "Threshold of Clipping", .number(min: 0, max: 100, default: 95, unit: .percent)),
        ParamSpec("gain", "Reduce amplitude to allow for restored peaks", .number(min: -30, max: 0, default: -9, unit: .decibels)),
    ]

    private let thresholdRatio: Float
    private let gain: Float
    private var peak: Float = 0
    private var level: Float = 0
    private var buffers: [[Float]] = []
    /// Absolute frame index of `buffers[c][0]`.
    private var bufferStart: Int64 = 0
    private var emitted: Int64 = 0
    private var received: Int64 = 0
    private var resolved = false
    /// Clipped runs rebuilt so far.
    public private(set) var repairedRuns = 0

    public init(parameters: EffectParameters) {
        let p = parameters.normalized(for: ClipFixProcessor.specs)
        thresholdRatio = Float(p.number("threshold", 95) / 100)
        gain = Float(Decibels.toLinear(p.number("gain", -9)))
    }

    public var needsAnalysisPass: Bool { true }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        buffers = Array(repeating: [], count: max(format.channelCount, 1))
        peak = 0
        bufferStart = 0
        emitted = 0
        received = 0
        resolved = false
        repairedRuns = 0
    }

    public func analyze(_ chunk: AudioChunk) throws {
        for ch in chunk.channels { peak = max(peak, VectorOps.peak(ch.base, chunk.frameCount)) }
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        if !resolved {
            resolved = true
            level = peak * thresholdRatio
        }
        for c in buffers.indices {
            buffers[c].append(contentsOf: chunk.channels[min(c, chunk.channels.count - 1)])
        }
        received += Int64(chunk.frameCount)
        while received - emitted >= Int64(ClipFixProcessor.coreSize + ClipFixProcessor.contextSize) {
            emitCore(length: ClipFixProcessor.coreSize, into: &output)
        }
    }

    public func finish(into output: inout AudioOutput) throws {
        if !resolved {
            resolved = true
            level = peak * thresholdRatio
        }
        while emitted < received {
            emitCore(length: Int(min(Int64(ClipFixProcessor.coreSize), received - emitted)), into: &output)
        }
    }

    private func emitCore(length: Int, into output: inout AudioOutput) {
        let coreStart = Int(emitted - bufferStart)
        for c in buffers.indices {
            var core = Array(buffers[c][coreStart..<(coreStart + length)])
            if level > 0 {
                repairRuns(buffers[c], coreStart: coreStart, length: length, into: &core)
            }
            if gain != 1 { core.withMutableBase { VectorOps.scale($0, length, by: gain) } }
            output.append(channel: c, core)
        }
        emitted += Int64(length)
        // Keep `contextSize` samples of history before the next core.
        let keepFrom = max(Int(emitted - bufferStart) - ClipFixProcessor.contextSize, 0)
        if keepFrom > 0 {
            for c in buffers.indices { buffers[c].removeFirst(keepFrom) }
            bufferStart += Int64(keepFrom)
        }
    }

    private func repairRuns(_ x: [Float], coreStart: Int, length: Int, into core: inout [Float]) {
        let windowStart = max(coreStart - ClipFixProcessor.contextSize, 0)
        let windowEnd = min(coreStart + length + ClipFixProcessor.contextSize, x.count)
        var i = windowStart
        while i < windowEnd {
            guard abs(x[i]) >= level else {
                i += 1
                continue
            }
            var j = i
            while j + 1 < windowEnd && abs(x[j + 1]) >= level && (x[j + 1] >= 0) == (x[i] >= 0) { j += 1 }
            defer { i = j + 1 }
            // Needs to overlap the core, have context inside the window, and be short enough.
            guard j >= coreStart, i < coreStart + length else { continue }
            let leftOK = i - windowStart >= 2
            let rightOK = windowEnd - 1 - j >= 2
            guard leftOK, rightOK, j - i + 1 <= ClipFixProcessor.maximumRunLength else { continue }
            guard let fitted = fitCubic(x, runStart: i, runEnd: j, lower: windowStart, upper: windowEnd) else { continue }
            for k in i...j where k >= coreStart && k < coreStart + length {
                let orig = x[k]
                let y = fitted[k - i]
                core[k - coreStart] = orig >= 0 ? max(y, orig) : min(y, orig)
            }
            if i >= coreStart { repairedRuns += 1 }
        }
    }

    /// Least-squares cubic through up to `supportPoints` unclipped samples on each side.
    private func fitCubic(_ x: [Float], runStart: Int, runEnd: Int, lower: Int, upper: Int) -> [Float]? {
        var ts: [Double] = [], ys: [Double] = []
        let mid = Double(runStart + runEnd) / 2
        let scale = 1 / Double(runEnd - runStart + 2 * ClipFixProcessor.supportPoints)
        var k = runStart - 1
        while k >= lower && ts.count < ClipFixProcessor.supportPoints && abs(x[k]) < level {
            ts.append((Double(k) - mid) * scale)
            ys.append(Double(x[k]))
            k -= 1
        }
        let leftCount = ts.count
        k = runEnd + 1
        while k < upper && ts.count - leftCount < ClipFixProcessor.supportPoints && abs(x[k]) < level {
            ts.append((Double(k) - mid) * scale)
            ys.append(Double(x[k]))
            k += 1
        }
        guard leftCount >= 2, ts.count - leftCount >= 2 else { return nil }
        // Normal equations for y = c0 + c1 t + c2 t² + c3 t³.
        var ata = [Double](repeating: 0, count: 16)
        var aty = [Double](repeating: 0, count: 4)
        for (t, y) in zip(ts, ys) {
            let powers = [1, t, t * t, t * t * t]
            for r in 0..<4 {
                aty[r] += powers[r] * y
                for c in 0..<4 { ata[r * 4 + c] += powers[r] * powers[c] }
            }
        }
        guard let coef = DynamicsKit.solveLinearSystem(ata, aty, n: 4) else { return nil }
        return (runStart...runEnd).map { idx in
            let t = (Double(idx) - mid) * scale
            return Float(coef[0] + t * (coef[1] + t * (coef[2] + t * coef[3])))
        }
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.clipFix",
        name: "Clip Fix",
        category: .noiseRepair,
        summary: "Rebuilds clipped peaks by interpolating the waveform around them.",
        params: specs,
        factoryPresets: [
            EffectPreset("Default", numbers: ["threshold": 95, "gain": -9]),
            EffectPreset("Hard Clipping (no gain change)", numbers: ["threshold": 99, "gain": 0]),
            EffectPreset("Soft Clipping", numbers: ["threshold": 90, "gain": -12]),
        ],
        offline: { ClipFixProcessor(parameters: $0) }
    )
}
