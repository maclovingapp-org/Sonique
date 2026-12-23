import Accelerate
import Foundation

/// Fundamental-frequency estimation with the YIN algorithm (de Cheveigné & Kawahara 2002).
/// Used by the Tuner, Change Pitch's note detection, and Plot Spectrum's note readout.
public enum PitchDetector {
    public struct Estimate: Sendable, Hashable {
        public var frequency: Double
        /// 0…1 (1 − aperiodicity).
        public var confidence: Double
    }

    /// Estimates the dominant pitch of `samples`.
    public static func detect(_ samples: UnsafeBufferPointer<Float>, sampleRate: Double, minHz: Double = 40, maxHz: Double = 2000, threshold: Double = 0.15) -> Estimate? {
        let n = samples.count
        let maxLag = min(Int(sampleRate / minHz), n / 2)
        let minLag = max(Int(sampleRate / maxHz), 2)
        guard maxLag > minLag + 2 else { return nil }
        let w = n - maxLag
        var d = [Float](repeating: 0, count: maxLag + 1)
        var diff = [Float](repeating: 0, count: w)
        let base = samples.base
        // Difference function d(τ) = Σ (x[j] − x[j+τ])².
        for tau in 1...maxLag {
            vDSP_vsub(base + tau, 1, base, 1, &diff, 1, vDSP_Length(w))
            var s: Float = 0
            vDSP_svesq(diff, 1, &s, vDSP_Length(w))
            d[tau] = s
        }
        // Cumulative mean normalized difference.
        var cmnd = [Double](repeating: 1, count: maxLag + 1)
        var running = 0.0
        for tau in 1...maxLag {
            running += Double(d[tau])
            cmnd[tau] = running > 0 ? Double(d[tau]) * Double(tau) / running : 1
        }
        var best = -1
        for tau in minLag...maxLag where cmnd[tau] < threshold {
            var t = tau
            while t + 1 <= maxLag && cmnd[t + 1] < cmnd[t] { t += 1 }
            best = t
            break
        }
        if best < 0 {
            // No dip below threshold: take the global minimum if reasonably periodic.
            guard let m = (minLag...maxLag).min(by: { cmnd[$0] < cmnd[$1] }), cmnd[m] < 0.5 else { return nil }
            best = m
        }
        // Parabolic interpolation around the dip.
        var refined = Double(best)
        if best > 1 && best < maxLag {
            let a = cmnd[best - 1], b = cmnd[best], c = cmnd[best + 1]
            let denom = a - 2 * b + c
            if abs(denom) > 1e-12 { refined += 0.5 * (a - c) / denom }
        }
        return Estimate(frequency: sampleRate / refined, confidence: max(0, 1 - cmnd[best]))
    }

    public static func detect(_ samples: [Float], sampleRate: Double, minHz: Double = 40, maxHz: Double = 2000) -> Estimate? {
        samples.withUnsafeBufferPointer { detect($0, sampleRate: sampleRate, minHz: minHz, maxHz: maxHz) }
    }
}
