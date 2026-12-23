import Foundation

/// Accumulating mix kernels with block-size-independent rounding.
///
/// vDSP's multiply-accumulate routines (`vDSP_vsma`, `vDSP_vma`) process a vector body and
/// a scalar remainder whose rounding can differ (fused vs. separate multiply-add), so the
/// same sample can come out 1 ulp different depending on where a block boundary falls.
/// That would break render determinism (live output == mixdown, identical across buffer
/// sizes). These loops always use one fused multiply-add per sample; the optimizer
/// vectorizes them to `fmla`, so they cost the same as the vDSP calls. Pure multiplies and
/// adds (single rounding either way) still use vDSP.
enum MixKernels {
    /// `dst[i] += src[i] × g`
    @inline(__always)
    static func multiplyAdd(_ src: UnsafePointer<Float>, _ g: Float, _ dst: UnsafeMutablePointer<Float>, _ n: Int) {
        for i in RTRange(0, n) { dst[i] = dst[i].addingProduct(src[i], g) }
    }

    /// `dst[i] += src[i] × gains[i]`
    @inline(__always)
    static func multiplyAdd(_ src: UnsafePointer<Float>, _ gains: UnsafePointer<Float>, _ dst: UnsafeMutablePointer<Float>, _ n: Int) {
        for i in RTRange(0, n) { dst[i] = dst[i].addingProduct(src[i], gains[i]) }
    }

    /// `io[i] = io[i] × wet + dry[i] × (1 − wet)`
    @inline(__always)
    static func wetDry(_ io: UnsafeMutablePointer<Float>, _ dry: UnsafePointer<Float>, wet: Float, _ n: Int) {
        let d = 1 - wet
        for i in RTRange(0, n) { io[i] = (io[i] * wet).addingProduct(dry[i], d) }
    }

    /// `dst[i] (+)= src[i] × (g0 + (g1 − g0)·i/n)` — a fader ramp computed from the absolute
    /// index, so it does not accumulate rounding.
    @inline(__always)
    static func ramp(_ src: UnsafePointer<Float>, from g0: Float, to g1: Float, _ dst: UnsafeMutablePointer<Float>, accumulate: Bool, _ n: Int) {
        guard n > 0 else { return }
        let step = (g1 - g0) / Float(n)
        if accumulate {
            for i in RTRange(0, n) { dst[i] = dst[i].addingProduct(src[i], g0.addingProduct(step, Float(i))) }
        } else {
            for i in RTRange(0, n) { dst[i] = src[i] * g0.addingProduct(step, Float(i)) }
        }
    }
}
