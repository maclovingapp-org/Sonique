import Accelerate
import Foundation

/// A time-scale engine: consumes input at a variable ratio and appends stretched output.
protocol StretchEngine: AnyObject {
    /// Output duration ÷ input duration for frames analysed from now on.
    var ratio: Double { get set }
    func push(_ input: [UnsafeBufferPointer<Float>], count: Int)
    /// Appends every output frame that is final given the input so far.
    func run(into out: inout [[Float]])
    /// Treats the input as ended and appends everything that remains.
    func finish(into out: inout [[Float]])
}

/// Phase-locked phase vocoder (Laroche & Dolson 1999) for music.
///
/// * Fixed synthesis hop, variable analysis hop (so the ratio can glide).
/// * Identity phase locking: each spectral peak's phase is propagated from the peak it evolved
///   from in the previous frame (scaled peak tracking); bins in its region of influence keep
///   their analysed phase offset to the peak, which preserves the vertical coherence of partials.
/// * Transient preservation: spectral-flux onsets reset the phase of rising peaks to the
///   analysed phase so attacks stay sharp instead of smearing.
/// * Multichannel coherence: phase propagation runs once on the channel sum and the same
///   per-bin rotation is applied to every channel, so inter-channel phase (the stereo image)
///   is preserved exactly.
final class PhaseVocoderEngine: StretchEngine {
    var ratio: Double
    private let fftSize: Int
    private let hop: Int
    private let bins: Int
    private let channelCount: Int
    private let fft: RealFFT
    private let window: [Float]
    private let history: CreativeKit.InputHistory
    private let ola: CreativeKit.OverlapAdder
    private var analysisCenter: Double
    private var synthesisCenter: Int
    private var previousCenter = 0
    private var hasPrevious = false
    private var framesSinceReset = 0
    private var fluxAverage = 0.0

    // Per-channel spectra and scratch (bins each).
    private var re: [[Float]]
    private var im: [[Float]]
    private var frame: [Float]
    private var refRe: [Float]
    private var refIm: [Float]
    private var magnitude: [Float]
    private var phase: [Float]
    private var previousMagnitude: [Float]
    private var previousPhase: [Double]
    private var synthPhase: [Double]
    private var previousSynthPhase: [Double]
    private var owner: [Int]
    private var previousOwner: [Int]
    private var rotCos: [Float]
    private var rotSin: [Float]
    private var rotation: [Float]
    private var peaks: [Int] = []

    init(channelCount: Int, sampleRate: Double, ratio: Double) {
        self.ratio = ratio
        self.channelCount = max(channelCount, 1)
        fftSize = RealFFT.nextPowerOfTwo(max(Int(sampleRate / 12), 512))
        hop = fftSize / 8
        bins = fftSize / 2 + 1
        fft = RealFFT(size: fftSize)
        window = WindowFunction.hann.make(size: fftSize)
        history = CreativeKit.InputHistory(channelCount: self.channelCount)
        // Σ w² over overlapping periodic Hann frames = 3N / (8 hop).
        ola = CreativeKit.OverlapAdder(channelCount: self.channelCount, firstFrame: 0, gain: Float(8.0 * Double(hop) / (3.0 * Double(fftSize))))
        let firstFrame = -(fftSize / 2) / hop + 1
        analysisCenter = Double(firstFrame * hop) / ratio
        synthesisCenter = firstFrame * hop
        let zeros = [Float](repeating: 0, count: bins)
        re = Array(repeating: zeros, count: self.channelCount)
        im = re
        frame = [Float](repeating: 0, count: fftSize)
        refRe = zeros
        refIm = zeros
        magnitude = zeros
        phase = zeros
        previousMagnitude = zeros
        rotCos = zeros
        rotSin = zeros
        rotation = zeros
        previousPhase = [Double](repeating: 0, count: bins)
        synthPhase = previousPhase
        previousSynthPhase = previousPhase
        owner = [Int](repeating: 0, count: bins)
        previousOwner = Array(0..<bins)
        peaks.reserveCapacity(bins / 2)
    }

    /// Input frames the engine must see beyond the current output before it can emit it.
    var latency: Int { fftSize / 2 }

    func push(_ input: [UnsafeBufferPointer<Float>], count: Int) {
        history.append(input, count: count)
    }

    func run(into out: inout [[Float]]) {
        while true {
            let center = Int(analysisCenter.rounded())
            guard history.isAvailable(through: center + fftSize / 2) else { break }
            if history.ended && center - fftSize / 2 >= history.total { break }
            processFrame(center: center)
            ola.emit(upTo: synthesisCenter + hop - fftSize / 2, into: &out)
            synthesisCenter += hop
            analysisCenter += Double(hop) / max(ratio, 1e-3)
            history.discard(before: Int(analysisCenter.rounded()) - fftSize / 2 - 2)
        }
    }

    func finish(into out: inout [[Float]]) {
        history.ended = true
        run(into: &out)
        ola.emit(upTo: ola.writtenEnd, into: &out)
    }

    // MARK: - Frame processing

    private func processFrame(center: Int) {
        let n = vDSP_Length(bins)
        let start = center - fftSize / 2
        for c in 0..<channelCount {
            frame.withMutableBase { f in
                history.read(channel: c, from: start, count: fftSize, into: f)
                window.withBase { w in vDSP_vmul(f, 1, w, 1, f, 1, vDSP_Length(fftSize)) }
                re[c].withMutableBase { r in im[c].withMutableBase { i in fft.forward(f, real: r, imag: i) } }
            }
        }
        // Reference spectrum = channel sum.
        refRe.withMutableBase { r in re[0].withBase { r.update(from: $0, count: bins) } }
        refIm.withMutableBase { i in im[0].withBase { i.update(from: $0, count: bins) } }
        if channelCount > 1 {
            for c in 1..<channelCount {
                vDSP_vadd(refRe, 1, re[c], 1, &refRe, 1, n)
                vDSP_vadd(refIm, 1, im[c], 1, &refIm, 1, n)
            }
        }
        refRe.withMutableBase { r in
            refIm.withMutableBase { i in
                var split = DSPSplitComplex(realp: r, imagp: i)
                magnitude.withMutableBase { vDSP_zvabs(&split, 1, $0, 1, n) }
                var count = Int32(bins)
                phase.withMutableBase { vvatan2f($0, i, r, &count) }
            }
        }
        let hopActual = hasPrevious ? center - previousCenter : 0
        if hasPrevious && hopActual > 0 {
            propagatePhases(analysisHop: hopActual, onset: detectOnset())
        } else {
            for k in 0..<bins { synthPhase[k] = Double(phase[k]) }
            for k in 0..<bins { owner[k] = k }
            framesSinceReset = 0
        }
        applyRotation()
        synthesize()
        swap(&previousSynthPhase, &synthPhase)
        swap(&previousOwner, &owner)
        for k in 0..<bins { previousPhase[k] = Double(phase[k]) }
        swap(&previousMagnitude, &magnitude)
        previousCenter = center
        hasPrevious = true
        framesSinceReset += 1
    }

    /// Normalised positive spectral flux against an adaptive threshold.
    private func detectOnset() -> Bool {
        var total: Float = 0
        vDSP_sve(magnitude, 1, &total, vDSP_Length(bins))
        guard total > 1e-6 else { return false }
        var rise: Float = 0
        for k in 0..<bins {
            let d = magnitude[k] - previousMagnitude[k]
            if d > 0 { rise += d }
        }
        let flux = Double(rise / total)
        let onset = flux > max(0.25, 2.5 * fluxAverage) && framesSinceReset >= 4
        fluxAverage = 0.9 * fluxAverage + 0.1 * flux
        return onset
    }

    private func propagatePhases(analysisHop: Int, onset: Bool) {
        findPeaks()
        let ha = Double(analysisHop)
        let hs = Double(hop)
        let binOmega = 2 * Double.pi / Double(fftSize)
        guard !peaks.isEmpty else {
            // Silence: plain phase-vocoder advance per bin.
            for k in 0..<bins {
                let omega = binOmega * Double(k)
                let dev = CreativeKit.princarg(Double(phase[k]) - previousPhase[k] - omega * ha)
                synthPhase[k] = CreativeKit.princarg(previousSynthPhase[k] + hs * (omega + dev / ha))
                owner[k] = k
            }
            return
        }
        // Regions of influence: split at the magnitude trough between neighbouring peaks.
        var regionStart = 0
        for (i, p) in peaks.enumerated() {
            var regionEnd = bins
            if i + 1 < peaks.count {
                let q = peaks[i + 1]
                var trough = p
                for k in p...q where magnitude[k] < magnitude[trough] { trough = k }
                regionEnd = max(trough, p + 1)
            }
            let p0 = previousOwner[p]
            let omega = binOmega * Double(p)
            let peakPhase = Double(phase[p])
            let reset = onset && magnitude[p] > 1.5 * previousMagnitude[p]
            let target: Double
            if reset {
                target = peakPhase
            } else {
                let dev = CreativeKit.princarg(peakPhase - previousPhase[p0] - omega * ha)
                target = CreativeKit.princarg(previousSynthPhase[p0] + hs * (omega + dev / ha))
            }
            for k in regionStart..<regionEnd {
                synthPhase[k] = target + (Double(phase[k]) - peakPhase)
                owner[k] = p
            }
            regionStart = regionEnd
        }
        if onset { framesSinceReset = 0 }
    }

    private func findPeaks() {
        peaks.removeAll(keepingCapacity: true)
        var maxMag: Float = 0
        vDSP_maxv(magnitude, 1, &maxMag, vDSP_Length(bins))
        let floor = maxMag * 1e-4
        guard maxMag > 0, bins > 4 else { return }
        for k in 2..<(bins - 2) {
            let m = magnitude[k]
            if m > floor && m > magnitude[k - 1] && m >= magnitude[k + 1] && m > magnitude[k - 2] && m >= magnitude[k + 2] {
                peaks.append(k)
            }
        }
    }

    private func applyRotation() {
        for k in 0..<bins { rotation[k] = Float(synthPhase[k] - Double(phase[k])) }
        var count = Int32(bins)
        rotSin.withMutableBase { s in rotCos.withMutableBase { c in rotation.withBase { vvsincosf(s, c, $0, &count) } } }
        let n = vDSP_Length(bins)
        for ch in 0..<channelCount {
            re[ch].withMutableBase { r in
                im[ch].withMutableBase { i in
                    var x = DSPSplitComplex(realp: r, imagp: i)
                    rotCos.withMutableBase { c in
                        rotSin.withMutableBase { s in
                            var rot = DSPSplitComplex(realp: c, imagp: s)
                            vDSP_zvmul(&x, 1, &rot, 1, &x, 1, n, 1)
                        }
                    }
                }
            }
        }
    }

    private func synthesize() {
        let start = synthesisCenter - fftSize / 2
        for c in 0..<channelCount {
            frame.withMutableBase { f in
                re[c].withBase { r in im[c].withBase { i in fft.inverse(real: r, imag: i, output: f) } }
                window.withBase { w in vDSP_vmul(f, 1, w, 1, f, 1, vDSP_Length(fftSize)) }
                ola.add(channel: c, at: start, f, count: fftSize)
            }
        }
    }
}
