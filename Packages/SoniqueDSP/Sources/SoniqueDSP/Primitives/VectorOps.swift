import Accelerate
import Foundation

/// Thin vDSP helpers used across effects, analyzers and the engine.
public enum VectorOps {
    /// Whether every sample is a number (no NaN, no infinity). Real-time safe.
    @inline(__always) public static func isFinite(_ p: UnsafePointer<Float>, _ n: Int) -> Bool {
        guard n > 0 else { return true }
        // Any NaN or infinity makes the sum non-finite; only then (or on overflow) look sample by sample.
        var sum: Float = 0
        vDSP_sve(p, 1, &sum, vDSP_Length(n))
        if sum.isFinite { return true }
        var i = 0
        while i < n {
            if !p[i].isFinite { return false }
            i += 1
        }
        return true
    }

    /// Replaces NaN and infinite samples with silence; other samples are untouched. Real-time safe.
    @inline(__always) public static func silenceNonFinite(_ p: UnsafeMutablePointer<Float>, _ n: Int) {
        if isFinite(p, n) { return }
        var i = 0
        while i < n {
            if !p[i].isFinite { p[i] = 0 }
            i += 1
        }
    }

    /// Maximum absolute sample.
    @inline(__always) public static func peak(_ p: UnsafePointer<Float>, _ n: Int) -> Float {
        guard n > 0 else { return 0 }
        var m: Float = 0
        vDSP_maxmgv(p, 1, &m, vDSP_Length(n))
        return m
    }

    /// Root-mean-square level.
    @inline(__always) public static func rms(_ p: UnsafePointer<Float>, _ n: Int) -> Float {
        guard n > 0 else { return 0 }
        var r: Float = 0
        vDSP_rmsqv(p, 1, &r, vDSP_Length(n))
        return r
    }

    /// Sum of squares (energy).
    @inline(__always) public static func sumOfSquares(_ p: UnsafePointer<Float>, _ n: Int) -> Float {
        guard n > 0 else { return 0 }
        var r: Float = 0
        vDSP_svesq(p, 1, &r, vDSP_Length(n))
        return r
    }

    @inline(__always) public static func mean(_ p: UnsafePointer<Float>, _ n: Int) -> Float {
        guard n > 0 else { return 0 }
        var r: Float = 0
        vDSP_meanv(p, 1, &r, vDSP_Length(n))
        return r
    }

    /// In-place multiply by a scalar.
    @inline(__always) public static func scale(_ p: UnsafeMutablePointer<Float>, _ n: Int, by g: Float) {
        var gg = g
        vDSP_vsmul(p, 1, &gg, p, 1, vDSP_Length(n))
    }

    /// dst += src × g
    @inline(__always) public static func mixAdd(_ src: UnsafePointer<Float>, into dst: UnsafeMutablePointer<Float>, _ n: Int, gain g: Float = 1) {
        var gg = g
        vDSP_vsma(src, 1, &gg, dst, 1, dst, 1, vDSP_Length(n))
    }

    /// dst[i] = src[i] × ramp from g0 to g1 (linear).
    public static func rampMultiply(_ src: UnsafePointer<Float>, _ dst: UnsafeMutablePointer<Float>, _ n: Int, from g0: Float, to g1: Float) {
        guard n > 0 else { return }
        var start = g0
        var step = n > 1 ? (g1 - g0) / Float(n) : 0
        vDSP_vrampmul(src, 1, &start, &step, dst, 1, vDSP_Length(n))
    }

    /// Adds a scalar (DC offset).
    @inline(__always) public static func add(_ p: UnsafeMutablePointer<Float>, _ n: Int, _ v: Float) {
        var vv = v
        vDSP_vsadd(p, 1, &vv, p, 1, vDSP_Length(n))
    }

    /// Hard-clips to ±limit.
    @inline(__always) public static func clip(_ p: UnsafeMutablePointer<Float>, _ n: Int, limit: Float) {
        var lo = -limit, hi = limit
        vDSP_vclip(p, 1, &lo, &hi, p, 1, vDSP_Length(n))
    }

    /// Converts linear magnitudes to dB (20·log10) with a floor.
    public static func toDecibels(_ p: UnsafePointer<Float>, _ out: UnsafeMutablePointer<Float>, _ n: Int, floor: Float = -144) {
        var one: Float = 1
        vDSP_vdbcon(p, 1, &one, out, 1, vDSP_Length(n), 1)
        var lo = floor, hi = Float.greatestFiniteMagnitude
        vDSP_vclip(out, 1, &lo, &hi, out, 1, vDSP_Length(n))
    }
}
