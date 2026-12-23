import Accelerate
import Foundation
import SoniqueDSP

/// Loopback latency measurement: play a known burst, record it back (host-time aligned to
/// the start of playback), and find the delay by FFT cross-correlation.
public enum LatencyMeasurement {
    /// Result of analysing one loopback capture.
    public struct Estimate: Sendable, Hashable {
        /// Delay of the recording relative to the reference, in frames.
        public var lagFrames: Int
        /// Delay in milliseconds.
        public var milliseconds: Double
        /// Correlation peak ÷ the strongest peak outside ±2 ms of it (≥ ~3 is trustworthy).
        public var confidence: Double
    }

    /// The test signal: 100 ms of silence, then three different 60 ms linear chirps
    /// (up 300 Hz→6 kHz, down 6 kHz→300 Hz, up 1→9 kHz; −6 dBFS, Hann-edged) 250 ms apart.
    /// Distinct chirps give one sharp, unambiguous correlation peak.
    public static func testSignal(sampleRate: Double) -> [Float] {
        let lead = Int(0.1 * sampleRate)
        let chirp = Int(0.06 * sampleRate)
        let gap = Int(0.25 * sampleRate)
        var out = [Float](repeating: 0, count: lead + 3 * gap + chirp)
        let sweeps: [(Double, Double)] = [(300, 6_000), (6_000, 300), (1_000, 9_000)]
        let duration = Double(chirp) / sampleRate
        for (k, (f0, f1)) in sweeps.enumerated() {
            let base = lead + k * gap
            for i in 0..<chirp {
                let t = Double(i) / sampleRate
                let phase = 2 * Double.pi * (f0 * t + (f1 - f0) * t * t / (2 * duration))
                let edge = min(1, min(Double(i), Double(chirp - 1 - i)) / (0.004 * sampleRate))
                let window = 0.5 - 0.5 * cos(Double.pi * edge)
                out[base + i] = Float(0.5 * window * sin(phase))
            }
        }
        return out
    }

    /// Finds the lag (0…`maxLag` frames) at which `recorded` best matches `reference`.
    public static func estimate(reference: [Float], recorded: [Float], sampleRate: Double, maxLag: Int) -> Estimate? {
        guard !reference.isEmpty, !recorded.isEmpty, maxLag > 0 else { return nil }
        let n = RealFFT.nextPowerOfTwo(reference.count + recorded.count)
        let fft = RealFFT(size: n)
        let bins = n / 2 + 1
        var a = [Float](repeating: 0, count: n), b = [Float](repeating: 0, count: n)
        for i in 0..<recorded.count { a[i] = recorded[i] }
        for i in 0..<reference.count { b[i] = reference[i] }
        var ar = [Float](repeating: 0, count: bins), ai = ar, br = ar, bi = ar
        a.withBase { p in ar.withMutableBase { r in ai.withMutableBase { im in fft.forward(p, real: r, imag: im) } } }
        b.withBase { p in br.withMutableBase { r in bi.withMutableBase { im in fft.forward(p, real: r, imag: im) } } }
        // Cross-spectrum A · conj(B), then inverse → correlation at each lag.
        var cr = [Float](repeating: 0, count: bins), ci = cr
        for k in 0..<bins {
            cr[k] = ar[k] * br[k] + ai[k] * bi[k]
            ci[k] = ai[k] * br[k] - ar[k] * bi[k]
        }
        var corr = [Float](repeating: 0, count: n)
        cr.withBase { r in ci.withBase { im in corr.withMutableBase { fft.inverse(real: r, imag: im, output: $0) } } }
        let limit = min(maxLag, n - 1)
        var best = 0
        var bestValue: Float = -.infinity
        for lag in 0...limit where corr[lag] > bestValue {
            bestValue = corr[lag]
            best = lag
        }
        guard bestValue > 0 else { return nil }
        let exclusion = max(Int(0.002 * sampleRate), 1)
        var second: Float = 0
        for lag in 0...limit where abs(lag - best) > exclusion { second = max(second, abs(corr[lag])) }
        let confidence = second > 0 ? Double(bestValue / second) : .infinity
        return Estimate(lagFrames: best, milliseconds: Double(best) / sampleRate * 1_000, confidence: confidence)
    }
}
