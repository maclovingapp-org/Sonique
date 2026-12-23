import Accelerate
import Foundation

/// A power-of-two real FFT built on `vDSP_fft_zrip`, scaled to the textbook DFT.
///
/// Forward: `X[k] = Σ x[n]·e^(−j2πkn/N)` for k in 0...N/2 (N/2 + 1 bins, DC and Nyquist
/// imaginary parts are 0). Inverse reverses this exactly. Not thread-safe: use one instance
/// per thread; all buffers are preallocated so `forward`/`inverse` never allocate.
public final class RealFFT: @unchecked Sendable {
    public let size: Int
    public let log2n: vDSP_Length
    public var binCount: Int { size / 2 + 1 }
    private let setup: FFTSetup
    private let splitReal: UnsafeMutablePointer<Float>
    private let splitImag: UnsafeMutablePointer<Float>

    /// - Parameter size: power of two ≥ 2.
    public init(size: Int) {
        precondition(size >= 2 && size & (size - 1) == 0, "FFT size must be a power of two")
        self.size = size
        log2n = vDSP_Length(log2(Double(size)))
        guard let s = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            fatalError("vDSP_create_fftsetup failed for size \(size)")
        }
        setup = s
        splitReal = .allocate(capacity: size / 2)
        splitImag = .allocate(capacity: size / 2)
        splitReal.initialize(repeating: 0, count: size / 2)
        splitImag.initialize(repeating: 0, count: size / 2)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
        splitReal.deallocate()
        splitImag.deallocate()
    }

    /// Smallest power of two ≥ n.
    public static func nextPowerOfTwo(_ n: Int) -> Int {
        var p = 1
        while p < n { p <<= 1 }
        return p
    }

    /// Forward transform. `real` and `imag` must hold `binCount` values.
    public func forward(_ input: UnsafePointer<Float>, real: UnsafeMutablePointer<Float>, imag: UnsafeMutablePointer<Float>) {
        let half = size / 2
        var split = DSPSplitComplex(realp: splitReal, imagp: splitImag)
        input.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half)) }
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
        var scale: Float = 0.5
        vDSP_vsmul(splitReal, 1, &scale, splitReal, 1, vDSP_Length(half))
        vDSP_vsmul(splitImag, 1, &scale, splitImag, 1, vDSP_Length(half))
        // Unpack: zrip stores Nyquist in imag[0].
        real[0] = splitReal[0]
        imag[0] = 0
        real[half] = splitImag[0]
        imag[half] = 0
        (real + 1).update(from: splitReal + 1, count: half - 1)
        (imag + 1).update(from: splitImag + 1, count: half - 1)
    }

    /// Inverse transform of `binCount` bins back to `size` real samples.
    public func inverse(real: UnsafePointer<Float>, imag: UnsafePointer<Float>, output: UnsafeMutablePointer<Float>) {
        let half = size / 2
        splitReal[0] = real[0]
        splitImag[0] = real[half]
        (splitReal + 1).update(from: real + 1, count: half - 1)
        (splitImag + 1).update(from: imag + 1, count: half - 1)
        var split = DSPSplitComplex(realp: splitReal, imagp: splitImag)
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
        output.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(half)) }
        var scale = 1 / Float(size)
        vDSP_vsmul(output, 1, &scale, output, 1, vDSP_Length(size))
    }

    /// |X[k]|² for each bin.
    public func powerSpectrum(_ input: UnsafePointer<Float>, into power: UnsafeMutablePointer<Float>) {
        let bins = binCount
        withUnsafeTemporaryAllocation(of: Float.self, capacity: bins * 2) { tmp in
            let re = tmp.base
            let im = re + bins
            forward(input, real: re, imag: im)
            var split = DSPSplitComplex(realp: re, imagp: im)
            vDSP_zvmags(&split, 1, power, 1, vDSP_Length(bins))
        }
    }
}
