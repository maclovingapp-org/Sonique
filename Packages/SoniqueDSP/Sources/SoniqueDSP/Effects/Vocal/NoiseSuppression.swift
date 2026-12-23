import Accelerate
import Foundation

/// Noise Suppression (voice): a statistical speech-enhancement filter that needs no noise
/// profile. Classic signal processing — not machine learning:
///
/// 1. STFT (≈ 43 ms Hann, 75 % overlap) of the channel average (gains are shared by all
///    channels so the stereo image is untouched).
/// 2. Noise power tracking by MCRA (Cohen & Berdugo 2001): time/frequency-smoothed power,
///    running minimum over ~1 s windows, speech-presence probability, and a presence-weighted
///    recursive noise update.
/// 3. Decision-directed a-priori SNR (Ephraim & Malah 1984, α = 0.98).
/// 4. Log-spectral-amplitude MMSE gain (Ephraim & Malah 1985), floored at the suppression
///    amount, smoothed across neighbouring bins and with a slow release over time to avoid
///    "musical noise".
/// 5. Voice-band emphasis: outside ~100 Hz–7 kHz the floor and gain are lowered further.
public final class NoiseSuppression: OfflineProcessor {
    private let floorGain: Double
    private let emphasis: Double
    private var stft: STFTProcessor?
    private var bins = 0
    private var hopsPerWindow = 1
    private var frameCount = 0
    private var power: [Float] = []
    private var scratch: [Float] = []
    private var smoothed: [Double] = []
    private var minimum: [Double] = []
    private var runningMin: [Double] = []
    private var presence: [Double] = []
    private var noise: [Double] = []
    private var previousCleanPower: [Double] = []
    private var gains: [Double] = []
    private var previousGains: [Double] = []
    private var outGains: [Float] = []
    private var bandWeight: [Double] = []

    /// - Parameters:
    ///   - reductionDB: maximum attenuation of noise-only bins.
    ///   - voiceEmphasis: 0…1, extra suppression outside the voice band.
    public init(reductionDB: Double, voiceEmphasis: Double) {
        floorGain = Decibels.toLinear(-max(reductionDB, 0))
        emphasis = min(max(voiceEmphasis, 0), 1)
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        let size = RealFFT.nextPowerOfTwo(max(Int(format.sampleRate * 0.032), 256))
        let s = STFTProcessor(fftSize: size, overlap: 4, channelCount: max(format.channelCount, 1), sampleRate: format.sampleRate)
        stft = s
        bins = size / 2 + 1
        hopsPerWindow = max(Int(1.0 * format.sampleRate / Double(s.hopSize)), 8)
        frameCount = 0
        power = [Float](repeating: 0, count: bins)
        scratch = power
        outGains = [Float](repeating: 1, count: bins)
        smoothed = [Double](repeating: 0, count: bins)
        minimum = smoothed
        runningMin = smoothed
        presence = smoothed
        noise = smoothed
        previousCleanPower = smoothed
        gains = [Double](repeating: 1, count: bins)
        previousGains = gains
        // 1 inside the voice band, ramping to 0 outside (raised-cosine edges).
        bandWeight = (0..<bins).map { k in
            let f = s.frame.frequency(ofBin: k)
            let low = f >= 150 ? 1 : (f <= 70 ? 0 : 0.5 - 0.5 * cos(Double.pi * (f - 70) / 80))
            let high = f <= 7_000 ? 1 : (f >= 9_000 ? 0 : 0.5 + 0.5 * cos(Double.pi * (f - 7_000) / 2_000))
            return low * high
        }
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        stft?.process(chunk, into: &output) { self.enhance($0) }
    }

    public func finish(into output: inout AudioOutput) throws {
        stft?.finish(into: &output) { self.enhance($0) }
    }

    /// Exponential integral E1(x) (series below 1, rational approximation above; A&S 5.1.54).
    @inline(__always)
    static func expint(_ x: Double) -> Double {
        let x = max(x, 1e-10)
        if x < 1 {
            return -0.577_215_66 - log(x) + x - x * x / 4 + x * x * x / 18 - x * x * x * x / 96 + x * x * x * x * x / 600
        }
        return exp(-x) / x * (x * x + 2.334_733 * x + 0.250_621) / (x * x + 3.330_657 * x + 1.681_534)
    }

    private func enhance(_ frame: SpectralFrame) {
        let channels = frame.real.count
        // Average power across channels.
        power.withMutableBase { p in
            frame.power(channel: 0, into: p)
            if channels > 1 {
                scratch.withMutableBase { s in
                    for c in 1..<channels {
                        frame.power(channel: c, into: s)
                        vDSP_vadd(p, 1, s, 1, p, 1, vDSP_Length(bins))
                    }
                }
                VectorOps.scale(p, bins, by: 1 / Float(channels))
            }
        }
        trackNoise()
        computeGains()
        for k in 0..<bins { outGains[k] = Float(gains[k]) }
        outGains.withBase { g in for c in 0..<channels { frame.applyGains(channel: c, g) } }
        frameCount += 1
    }

    /// MCRA noise estimate update.
    private func trackNoise() {
        let alphaS = 0.8, alphaP = 0.2, alphaD = 0.95, delta = 5.0
        let first = frameCount == 0
        let initial = frameCount < 12
        for k in 0..<bins {
            let left = Double(power[max(k - 1, 0)]), right = Double(power[min(k + 1, bins - 1)])
            let sf = 0.25 * left + 0.5 * Double(power[k]) + 0.25 * right
            smoothed[k] = first ? sf : alphaS * smoothed[k] + (1 - alphaS) * sf
            if first {
                minimum[k] = smoothed[k]
                runningMin[k] = smoothed[k]
                noise[k] = Double(power[k])
                continue
            }
            minimum[k] = min(minimum[k], smoothed[k])
            runningMin[k] = min(runningMin[k], smoothed[k])
            if initial {
                // Assume the first ~130 ms are representative of the noise.
                noise[k] += (Double(power[k]) - noise[k]) / Double(frameCount + 1)
                continue
            }
            let speech = smoothed[k] > delta * max(minimum[k], 1e-20) ? 1.0 : 0.0
            presence[k] = alphaP * presence[k] + (1 - alphaP) * speech
            let a = alphaD + (1 - alphaD) * presence[k]
            noise[k] = a * noise[k] + (1 - a) * Double(power[k])
        }
        if frameCount > 0 && frameCount % hopsPerWindow == 0 {
            for k in 0..<bins {
                minimum[k] = min(runningMin[k], smoothed[k])
                runningMin[k] = smoothed[k]
            }
        }
    }

    /// Decision-directed a-priori SNR and log-MMSE gain with floor and smoothing.
    private func computeGains() {
        let alpha = 0.98
        let xiMin = floorGain * floorGain
        for k in 0..<bins {
            let lambda = max(noise[k], 1e-20)
            let y = Double(power[k])
            let gamma = min(y / lambda, 1e4)
            let xi = frameCount == 0 ? max(gamma - 1, xiMin) : max(alpha * previousCleanPower[k] / lambda + (1 - alpha) * max(gamma - 1, 0), xiMin)
            let v = xi * gamma / (1 + xi)
            var g = min(xi / (1 + xi) * exp(0.5 * NoiseSuppression.expint(v)), 1)
            let w = bandWeight[k]
            let floor = floorGain * (1 - emphasis * 0.9 * (1 - w))
            g = max(g * (1 - emphasis * 0.5 * (1 - w)), floor)
            gains[k] = g
            previousCleanPower[k] = g * g * y
        }
        // Frequency smoothing (3-tap) and slow release over time.
        var prev = gains[0]
        for k in 0..<bins {
            let current = gains[k]
            let next = gains[min(k + 1, bins - 1)]
            let smoothedGain = 0.25 * prev + 0.5 * current + 0.25 * next
            prev = current
            let released = max(smoothedGain, previousGains[k] * 0.7)
            gains[k] = min(max(released, floorGain * (1 - emphasis * 0.9)), 1)
            previousGains[k] = gains[k]
        }
    }
}
