import Accelerate
import Foundation

/// ITU-R BS.1770-4 / EBU R128 loudness measurement: momentary (400 ms), short-term (3 s),
/// gated integrated loudness, loudness range (EBU Tech 3342), sample peak and 4× true peak.
///
/// `process` never allocates once the history capacity (default 12 h) is reserved, so the
/// engine can run it on its metering thread.
public final class LoudnessMeter: @unchecked Sendable {
    public let sampleRate: Double
    public let channelCount: Int
    /// Treat a mono signal as dual-mono (+3 dB), as EBU R128 s1 recommends for mono speech.
    public var dualMono: Bool

    private var preCoeffs = BiquadCoefficients.identity
    private var rlbCoeffs = BiquadCoefficients.identity
    private var pre: [BiquadState]
    private var rlb: [BiquadState]
    private let weights: [Double]
    private let stepFrames: Int
    private var stepEnergy: [Double]
    private var stepFill = 0
    /// Ring of the last 30 per-step (100 ms) mean-square sums.
    private var recentSteps: [Double]
    private var recentCount = 0
    private var recentHead = 0
    /// History of 400 ms block energies for integrated gating.
    private var blockEnergies: [Double]
    /// History of 3 s short-term loudness values for LRA.
    private var shortTermValues: [Double]
    private var scratch: [Float]
    private let truePeak: TruePeakDetector

    public private(set) var samplePeak: Float = 0

    public init(sampleRate: Double, channelCount: Int, dualMono: Bool = false, historyHours: Double = 12) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.dualMono = dualMono
        pre = Array(repeating: BiquadState(), count: channelCount)
        rlb = Array(repeating: BiquadState(), count: channelCount)
        // Channel weights for L, R, C, LFE(0), Ls, Rs.
        weights = (0..<channelCount).map { i in
            if channelCount >= 6 { return [1, 1, 1, 0, 1.41, 1.41][min(i, 5)] }
            if channelCount == 5 { return [1, 1, 1, 1.41, 1.41][i] }
            return 1
        }
        stepFrames = max(Int(sampleRate / 10), 1)
        stepEnergy = Array(repeating: 0, count: channelCount)
        recentSteps = Array(repeating: 0, count: 30)
        let steps = Int(historyHours * 36_000)
        blockEnergies = []
        blockEnergies.reserveCapacity(steps)
        shortTermValues = []
        shortTermValues.reserveCapacity(steps)
        scratch = Array(repeating: 0, count: 8192)
        truePeak = TruePeakDetector(channels: channelCount)
        designKWeighting()
    }

    private func designKWeighting() {
        // Coefficients derived for any sample rate (as in libebur128).
        var f0 = 1681.974450955533
        let G = 3.999843853973347
        var Q = 0.7071752369554196
        var K = tan(Double.pi * f0 / sampleRate)
        let Vh = pow(10, G / 20)
        let Vb = pow(Vh, 0.4996667741545416)
        var a0 = 1 + K / Q + K * K
        preCoeffs = BiquadCoefficients(
            b0: (Vh + Vb * K / Q + K * K) / a0,
            b1: 2 * (K * K - Vh) / a0,
            b2: (Vh - Vb * K / Q + K * K) / a0,
            a1: 2 * (K * K - 1) / a0,
            a2: (1 - K / Q + K * K) / a0)
        f0 = 38.13547087602444
        Q = 0.5003270373238773
        K = tan(Double.pi * f0 / sampleRate)
        a0 = 1 + K / Q + K * K
        rlbCoeffs = BiquadCoefficients(b0: 1, b1: -2, b2: 1, a1: 2 * (K * K - 1) / a0, a2: (1 - K / Q + K * K) / a0)
    }

    public func reset() {
        for i in 0..<channelCount {
            pre[i].reset()
            rlb[i].reset()
        }
        for i in stepEnergy.indices { stepEnergy[i] = 0 }
        stepFill = 0
        recentCount = 0
        recentHead = 0
        blockEnergies.removeAll(keepingCapacity: true)
        shortTermValues.removeAll(keepingCapacity: true)
        samplePeak = 0
        truePeak.reset()
    }

    /// Feeds planar audio.
    public func process(_ channels: [UnsafePointer<Float>], frameCount: Int) {
        var offset = 0
        while offset < frameCount {
            let n = min(frameCount - offset, stepFrames - stepFill, scratch.count)
            for c in 0..<min(channelCount, channels.count) {
                let src = channels[c] + offset
                samplePeak = max(samplePeak, VectorOps.peak(src, n))
                truePeak.process(channel: c, src, n)
                scratch.withMutableBase { buf in
                    buf.update(from: src, count: n)
                    pre[c].process(buf, count: n, preCoeffs)
                    rlb[c].process(buf, count: n, rlbCoeffs)
                    stepEnergy[c] += Double(VectorOps.sumOfSquares(buf, n))
                }
            }
            stepFill += n
            offset += n
            if stepFill == stepFrames { completeStep() }
        }
    }

    private func completeStep() {
        var weighted = 0.0
        for c in 0..<channelCount {
            weighted += weights[c] * stepEnergy[c]
            stepEnergy[c] = 0
        }
        if dualMono && channelCount == 1 { weighted *= 2 }
        stepFill = 0
        recentSteps[recentHead] = weighted
        recentHead = (recentHead + 1) % recentSteps.count
        recentCount = min(recentCount + 1, recentSteps.count)
        if recentCount >= 4 {
            let e = meanEnergy(steps: 4)
            if blockEnergies.count < blockEnergies.capacity { blockEnergies.append(e) }
        }
        if recentCount >= 30 {
            let st = LoudnessMeter.lufs(meanEnergy(steps: 30))
            if shortTermValues.count < shortTermValues.capacity { shortTermValues.append(st) }
        }
    }

    private func meanEnergy(steps: Int) -> Double {
        var s = 0.0
        for i in 1...steps { s += recentSteps[(recentHead - i + recentSteps.count) % recentSteps.count] }
        return s / Double(steps * stepFrames)
    }

    @inline(__always) static func lufs(_ energy: Double) -> Double {
        energy <= 0 ? -.infinity : -0.691 + 10 * log10(energy)
    }

    /// Loudness of the last 400 ms.
    public var momentary: Double { recentCount >= 4 ? LoudnessMeter.lufs(meanEnergy(steps: 4)) : -.infinity }

    /// Loudness of the last 3 s.
    public var shortTerm: Double {
        recentCount >= 1 ? LoudnessMeter.lufs(meanEnergy(steps: min(recentCount, 30))) : -.infinity
    }

    /// Gated integrated loudness of everything processed so far (LUFS).
    public var integrated: Double {
        let absGate = blockEnergies.filter { LoudnessMeter.lufs($0) > -70 }
        guard !absGate.isEmpty else { return -.infinity }
        let rel = LoudnessMeter.lufs(absGate.reduce(0, +) / Double(absGate.count)) - 10
        let gated = absGate.filter { LoudnessMeter.lufs($0) > rel }
        guard !gated.isEmpty else { return -.infinity }
        return LoudnessMeter.lufs(gated.reduce(0, +) / Double(gated.count))
    }

    /// Loudness range (LU), EBU Tech 3342.
    public var loudnessRange: Double {
        let abs = shortTermValues.filter { $0 > -70 }
        guard abs.count > 1 else { return 0 }
        let meanE = abs.map { pow(10, ($0 + 0.691) / 10) }.reduce(0, +) / Double(abs.count)
        let rel = LoudnessMeter.lufs(meanE) - 20
        let gated = abs.filter { $0 > rel }.sorted()
        guard gated.count > 1 else { return 0 }
        func pct(_ p: Double) -> Double { gated[min(Int((Double(gated.count - 1) * p).rounded()), gated.count - 1)] }
        return pct(0.95) - pct(0.10)
    }

    /// Maximum true peak (dBTP) across channels.
    public var truePeakDB: Double { Double(Decibels.fromLinear(max(truePeak.peak, samplePeak))) }

    /// One-shot measurement of whole buffers.
    public static func measure(_ channels: [[Float]], sampleRate: Double, dualMono: Bool = false) -> (integrated: Double, range: Double, truePeak: Double) {
        let m = LoudnessMeter(sampleRate: sampleRate, channelCount: channels.count, dualMono: dualMono, historyHours: Double(channels.first?.count ?? 0) / sampleRate / 3600 + 0.01)
        let n = channels.first?.count ?? 0
        var pos = 0
        while pos < n {
            let c = min(65_536, n - pos)
            withExtendedLifetime(channels) {
                let ptrs = channels.map { ch in ch.withUnsafeBufferPointer { $0.base + pos } }
                m.process(ptrs, frameCount: c)
            }
            pos += c
        }
        return (m.integrated, m.loudnessRange, m.truePeakDB)
    }
}

/// 4× oversampling true-peak detector (windowed-sinc polyphase interpolator, 12 taps/phase),
/// vectorized with `vDSP_conv`. Allocation-free after init.
public final class TruePeakDetector: @unchecked Sendable {
    private static let phases = 4
    private static let taps = 12
    private static let chunk = 4096
    /// Per phase, the kernel reversed for correlation.
    private let kernels: [[Float]]
    /// Per channel: (taps − 1) history samples followed by the current chunk.
    private var work: [[Float]]
    private var out: [Float]
    public private(set) var peak: Float = 0

    public init(channels: Int) {
        let total = TruePeakDetector.phases * TruePeakDetector.taps
        var h = [Float](repeating: 0, count: total)
        let center = Double(total - 1) / 2
        for i in 0..<total {
            let x = (Double(i) - center) / Double(TruePeakDetector.phases)
            let sinc = x == 0 ? 1 : sin(.pi * x) / (.pi * x)
            let w = 0.5 - 0.5 * cos(2 * .pi * Double(i) / Double(total - 1))
            h[i] = Float(sinc * w)
        }
        kernels = (0..<TruePeakDetector.phases).map { p in
            Array(stride(from: p, to: total, by: TruePeakDetector.phases).map { h[$0] }.reversed())
        }
        work = Array(repeating: Array(repeating: 0, count: TruePeakDetector.taps - 1 + TruePeakDetector.chunk), count: max(channels, 1))
        out = Array(repeating: 0, count: TruePeakDetector.chunk)
    }

    public func reset() {
        peak = 0
        for i in work.indices { for j in work[i].indices { work[i][j] = 0 } }
    }

    public func process(channel c: Int, _ p: UnsafePointer<Float>, _ n: Int) {
        guard c < work.count else { return }
        let h = TruePeakDetector.taps - 1
        var done = 0
        while done < n {
            let m = min(TruePeakDetector.chunk, n - done)
            work[c].withMutableBase { w in
                (w + h).update(from: p + done, count: m)
                out.withMutableBase { o in
                    for k in kernels {
                        k.withBase { kp in vDSP_conv(w, 1, kp, 1, o, 1, vDSP_Length(m), vDSP_Length(TruePeakDetector.taps)) }
                        peak = max(peak, VectorOps.peak(o, m))
                    }
                }
                // Keep the last h input samples as history.
                w.update(from: w + m, count: h)
            }
            done += m
        }
    }
}
