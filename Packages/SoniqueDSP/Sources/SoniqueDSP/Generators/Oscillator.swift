import Accelerate
import Foundation

extension MeasureKit {
    /// Tone/Chirp waveforms, in Audacity's menu order.
    public enum Waveform: Int, CaseIterable, Sendable {
        case sine, square, sawtooth, squareNoAlias, triangle

        /// Display names as Audacity 3.7 shows them.
        public static let names = ["Sine", "Square", "Sawtooth", "Square, no alias", "Triangle"]
    }

    /// A phase-accumulating oscillator that renders blocks of samples with per-sample frequency.
    ///
    /// Phase is accumulated in `Double` (cycles) so long tones stay in tune. Sawtooth uses
    /// PolyBLEP; "Square, no alias" is additive synthesis of odd harmonics below Nyquist with a
    /// Hann taper in the frequency domain (Audacity's algorithm). "Square" and "Triangle" are
    /// the naive shapes Audacity produces.
    struct Oscillator {
        let waveform: Waveform
        /// Phase in cycles, [0, 1).
        private(set) var phase: Double = 0
        private var phases: [Float] = []
        private var increments: [Float] = []
        private var work: [Float] = []
        private var work2: [Float] = []
        private var weights1: [Float] = []

        init(waveform: Waveform) {
            self.waveform = waveform
        }

        /// Renders `out.count` samples. `increment(i)` returns the frequency of sample `i` in
        /// cycles per sample (Hz / sample rate); it is clamped below Nyquist.
        mutating func render(_ out: UnsafeMutableBufferPointer<Float>, increment: (Int) -> Double) {
            let n = out.count
            guard n > 0 else { return }
            if phases.count < n {
                phases = [Float](repeating: 0, count: n)
                increments = phases
                work = phases
                work2 = phases
                weights1 = phases
            }
            var ph = phase
            for i in 0..<n {
                let inc = min(max(increment(i), 0), 0.4999)
                phases[i] = Float(ph)
                increments[i] = Float(inc)
                ph += inc
                if ph >= 1 { ph -= ph.rounded(.down) }
            }
            phase = ph
            let dst = out.base
            switch waveform {
            case .sine: renderSine(dst, n)
            case .square:
                for i in 0..<n { dst[i] = phases[i] < 0.5 ? 1 : -1 }
            case .sawtooth:
                for i in 0..<n {
                    var t = phases[i] + 0.5
                    if t >= 1 { t -= 1 }
                    dst[i] = 2 * t - 1 - Oscillator.polyBLEP(t, increments[i])
                }
            case .triangle:
                for i in 0..<n {
                    let f = phases[i]
                    dst[i] = f < 0.25 ? f * 4 : (f > 0.75 ? (f - 1) * 4 : (0.5 - f) * 4)
                }
            case .squareNoAlias: renderAdditiveSquare(dst, n)
            }
        }

        private mutating func renderSine(_ dst: UnsafeMutablePointer<Float>, _ n: Int) {
            var two: Float = 2
            var count = Int32(n)
            phases.withBase { p in
                work.withMutableBase { w in
                    vDSP_vsmul(p, 1, &two, w, 1, vDSP_Length(n))
                    vvsinpif(dst, w, &count)
                }
            }
        }

        /// Odd harmonics k < 200 below Nyquist, each weighted by (1 + cos(2πk·f/fs)) relative to
        /// the fundamental's weight, scaled by 4/π.
        private mutating func renderAdditiveSquare(_ dst: UnsafeMutablePointer<Float>, _ n: Int) {
            renderSine(dst, n)
            let len = vDSP_Length(n)
            var count = Int32(n)
            var minInc = Float.greatestFiniteMagnitude
            increments.withBase { vDSP_minv($0, 1, &minInc, len) }
            minInc = max(minInc, 1e-6)
            // Weight of the fundamental: a1 = 1 + cos(2π f/fs).
            increments.withBase { inc in
                weights1.withMutableBase { a1 in
                    var two: Float = 2
                    vDSP_vsmul(inc, 1, &two, a1, 1, len)
                    vvcospif(a1, a1, &count)
                    var one: Float = 1
                    vDSP_vsadd(a1, 1, &one, a1, 1, len)
                    var tiny: Float = 1e-9
                    var big: Float = 3
                    vDSP_vclip(a1, 1, &tiny, &big, a1, 1, len)
                }
            }
            var k = 3
            while k < 200 && Float(k) * minInc < 0.5 {
                var kf = Float(k)
                phases.withBase { p in
                    increments.withBase { inc in
                        work.withMutableBase { arg in
                            work2.withMutableBase { weight in
                                weights1.withBase { a1 in
                                    // sin(2π·frac(k·φ))
                                    vDSP_vsmul(p, 1, &kf, arg, 1, len)
                                    vDSP_vfrac(arg, 1, arg, 1, len)
                                    var two: Float = 2
                                    vDSP_vsmul(arg, 1, &two, arg, 1, len)
                                    vvsinpif(arg, arg, &count)
                                    // (1 + cos(2π·min(k·f, 0.5))) / (a1·k)
                                    vDSP_vsmul(inc, 1, &kf, weight, 1, len)
                                    var lo: Float = 0
                                    var hi: Float = 0.5
                                    vDSP_vclip(weight, 1, &lo, &hi, weight, 1, len)
                                    vDSP_vsmul(weight, 1, &two, weight, 1, len)
                                    vvcospif(weight, weight, &count)
                                    var one: Float = 1
                                    vDSP_vsadd(weight, 1, &one, weight, 1, len)
                                    vDSP_vdiv(a1, 1, weight, 1, weight, 1, len)
                                    var invK = 1 / kf
                                    vDSP_vsmul(weight, 1, &invK, weight, 1, len)
                                    vDSP_vma(arg, 1, weight, 1, dst, 1, dst, 1, len)
                                }
                            }
                        }
                    }
                }
                k += 2
            }
            VectorOps.scale(dst, n, by: Float(4 / Double.pi))
        }

        /// Polynomial band-limited step residual for a discontinuity at t = 0 (mod 1).
        @inline(__always) static func polyBLEP(_ t: Float, _ dt: Float) -> Float {
            guard dt > 0 else { return 0 }
            if t < dt {
                let x = t / dt
                return x + x - x * x - 1
            }
            if t > 1 - dt {
                let x = (t - 1) / dt
                return x * x + x + x + 1
            }
            return 0
        }
    }
}
