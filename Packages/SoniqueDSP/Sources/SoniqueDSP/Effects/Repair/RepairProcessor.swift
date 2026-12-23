import Foundation

extension DynamicsKit {
    /// How a host runs Repair: the damaged span (≤ 128 samples) is sent to the effect
    /// together with up to `contextFrames` intact frames before and after it; the effect
    /// rewrites only the damaged span and returns the context unchanged.
    ///
    /// ```swift
    /// let req = DynamicsKit.RepairRequest(damagedStart: s0, damagedLength: n, trackLength: len)
    /// // read frames req.readStart ..< req.readStart + req.readLength, run the effect with
    /// // req.parameters, and write back the same range.
    /// ```
    public struct RepairRequest: Sendable, Hashable {
        /// Intact frames the host should include on each side of the damaged span.
        public static let contextFrames = 256
        /// Longest span Repair accepts (Audacity's limit).
        public static let maximumRepairFrames = 128

        public var damagedStart: Int64
        public var damagedLength: Int
        public var trackLength: Int64

        public init(damagedStart: Int64, damagedLength: Int, trackLength: Int64) {
            self.damagedStart = damagedStart
            self.damagedLength = damagedLength
            self.trackLength = trackLength
        }

        public var contextBefore: Int { Int(min(Int64(RepairRequest.contextFrames), max(damagedStart, 0))) }

        public var contextAfter: Int {
            Int(min(Int64(RepairRequest.contextFrames), max(trackLength - damagedStart - Int64(damagedLength), 0)))
        }

        /// First frame to read (and write back).
        public var readStart: Int64 { damagedStart - Int64(contextBefore) }
        /// Frames to read (and write back).
        public var readLength: Int { contextBefore + damagedLength + contextAfter }
        /// Whether the span can be repaired.
        public var isValid: Bool { damagedLength >= 1 && damagedLength <= RepairRequest.maximumRepairFrames && contextBefore + contextAfter > 0 }

        /// Effect parameters describing this layout.
        public var parameters: EffectParameters {
            var p = EffectParameters.defaults(for: RepairProcessor.specs)
            p.set("contextBefore", Double(contextBefore))
            p.set("contextAfter", Double(contextAfter))
            return p
        }
    }

    /// Least-squares autoregressive interpolation of `samples[gapStart ..< gapStart + gapLength]`
    /// from the rest of the buffer (Audacity's `InterpolateAudio`). Returns the whole buffer
    /// with the gap filled. Deterministic: instead of Audacity's added dither, the normal
    /// equations get a tiny Tikhonov term.
    public static func interpolateGap(samples: [Float], gapStart: Int, gapLength: Int) -> [Float] {
        let len = samples.count
        guard gapLength > 0, gapStart >= 0, gapStart + gapLength <= len, gapLength < len else { return samples }
        if gapStart == 0 {
            // The method is asymmetric and weak when extrapolating left: solve it reversed.
            let reversed = Array(samples.reversed())
            return interpolateGap(samples: reversed, gapStart: len - gapLength, gapLength: gapLength).reversed()
        }
        let order = min(gapLength * 3, 50, max(gapStart - 1, len - (gapStart + gapLength) - 1))
        guard order >= 3, order < len else { return linearFill(samples, gapStart: gapStart, gapLength: gapLength) }
        let s = samples.map(Double.init)
        let p = order
        // Autoregression coefficients from all windows that avoid the gap.
        var x = [Double](repeating: 0, count: p * p)
        var b = [Double](repeating: 0, count: p)
        var i = 0
        while i + p < len {
            if i + p < gapStart || i >= gapStart + gapLength {
                for r in 0..<p {
                    let sr = s[i + r]
                    b[r] += s[i + p] * sr
                    for c in 0..<p { x[r * p + c] += sr * s[i + c] }
                }
            }
            i += 1
        }
        var trace = 0.0
        for r in 0..<p { trace += x[r * p + r] }
        let ridge = max(trace / Double(p) * 1e-9, 1e-15)
        for r in 0..<p { x[r * p + r] += ridge }
        guard let a = solveLinearSystem(x, b, n: p) else { return linearFill(samples, gapStart: gapStart, gapLength: gapLength) }
        // Rows r: s[r+p] − Σ a[c]·s[r+c] ≈ 0. Split into unknown (gap) and known columns.
        let rows = len - p
        let m = gapLength
        var ata = [Double](repeating: 0, count: m * m)
        var atk = [Double](repeating: 0, count: m)
        var rowU = [Double](repeating: 0, count: m)
        for r in 0..<rows {
            // Only rows touching the gap matter.
            guard r + p >= gapStart, r < gapStart + gapLength else { continue }
            for k in 0..<m { rowU[k] = 0 }
            var known = 0.0
            for col in r...(r + p) {
                let coeff = col == r + p ? 1 : -a[col - r]
                if col >= gapStart && col < gapStart + gapLength {
                    rowU[col - gapStart] = coeff
                } else {
                    known += coeff * s[col]
                }
            }
            for u in 0..<m where rowU[u] != 0 {
                atk[u] += rowU[u] * known
                for v in 0..<m where rowU[v] != 0 { ata[u * m + v] += rowU[u] * rowU[v] }
            }
        }
        guard let su = solveLinearSystem(ata, atk.map { -$0 }, n: m) else {
            return linearFill(samples, gapStart: gapStart, gapLength: gapLength)
        }
        var out = samples
        for k in 0..<m { out[gapStart + k] = Float(su[k]) }
        return out
    }

    private static func linearFill(_ samples: [Float], gapStart: Int, gapLength: Int) -> [Float] {
        logger.debug("Repair fell back to linear interpolation (\(gapLength) samples)")
        var out = samples
        let left = gapStart > 0 ? samples[gapStart - 1] : (gapStart + gapLength < samples.count ? samples[gapStart + gapLength] : 0)
        let right = gapStart + gapLength < samples.count ? samples[gapStart + gapLength] : left
        for k in 0..<gapLength {
            let t = Float(k + 1) / Float(gapLength + 1)
            out[gapStart + k] = left + (right - left) * t
        }
        return out
    }
}

/// Repair (Audacity's `Repair.cpp`): rebuilds a short damaged span (≤ 128 samples) by
/// autoregressive interpolation from the audio around it. See `DynamicsKit.RepairRequest`
/// for how the host supplies the surrounding context.
public final class RepairProcessor: OfflineProcessor {
    static let specs: [ParamSpec] = [
        ParamSpec("contextBefore", "Context before", .integer(min: -1, max: 100_000, default: -1, unit: .samples),
                  help: "Intact frames preceding the damaged span (−1: \(DynamicsKit.RepairRequest.contextFrames) when available).", advanced: true),
        ParamSpec("contextAfter", "Context after", .integer(min: -1, max: 100_000, default: -1, unit: .samples),
                  help: "Intact frames following the damaged span (−1: \(DynamicsKit.RepairRequest.contextFrames) when available).", advanced: true),
    ]

    private let requestedBefore: Int
    private let requestedAfter: Int
    private var input: [[Float]] = []
    private var total = 0

    public init(parameters: EffectParameters) {
        let p = parameters.normalized(for: RepairProcessor.specs)
        requestedBefore = p.int("contextBefore", -1)
        requestedAfter = p.int("contextAfter", -1)
    }

    /// Context layout for a selection of `total` frames.
    func layout(total: Int) -> (before: Int, gap: Int) {
        let ctx = DynamicsKit.RepairRequest.contextFrames
        let before = requestedBefore >= 0 ? requestedBefore : (total > 2 * ctx ? ctx : 0)
        let after = requestedAfter >= 0 ? requestedAfter : (total > 2 * ctx ? ctx : 0)
        return (min(before, total), max(total - before - after, 0))
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        total = Int(format.totalFrames)
        let (_, gap) = layout(total: total)
        if gap > DynamicsKit.RepairRequest.maximumRepairFrames {
            throw DynamicsKit.EffectError.selectionTooLong(maximumFrames: DynamicsKit.RepairRequest.maximumRepairFrames)
        }
        input = Array(repeating: [], count: max(format.channelCount, 1))
        for c in input.indices { input[c].reserveCapacity(total) }
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        for c in input.indices { input[c].append(contentsOf: chunk.channels[min(c, chunk.channels.count - 1)]) }
    }

    public func finish(into output: inout AudioOutput) throws {
        let (before, gap) = layout(total: input.first?.count ?? 0)
        for c in input.indices where c < output.channelCount {
            let fixed = gap > 0 && gap < input[c].count
                ? DynamicsKit.interpolateGap(samples: input[c], gapStart: before, gapLength: gap)
                : input[c]
            output.append(channel: c, fixed)
        }
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.repair",
        name: "Repair",
        category: .noiseRepair,
        summary: "Redraws a very short damaged section (up to 128 samples) from the audio around it.",
        params: specs,
        offline: { RepairProcessor(parameters: $0) }
    )
}
