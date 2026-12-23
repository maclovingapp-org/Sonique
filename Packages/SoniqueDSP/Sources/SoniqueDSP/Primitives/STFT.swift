import Accelerate
import Foundation

/// One analysis frame across all channels, handed to an `STFTProcessor` callback.
/// Modify `real`/`imag` in place to change the spectrum that gets resynthesized.
public final class SpectralFrame {
    public let binCount: Int
    public let fftSize: Int
    public let sampleRate: Double
    public let real: [UnsafeMutablePointer<Float>]
    public let imag: [UnsafeMutablePointer<Float>]
    /// Index of this frame (0-based) and the input frame at its window centre.
    public internal(set) var index: Int = 0
    public internal(set) var centerFrame: Int64 = 0

    init(channels: Int, fftSize: Int, sampleRate: Double) {
        self.fftSize = fftSize
        self.sampleRate = sampleRate
        binCount = fftSize / 2 + 1
        real = (0..<channels).map { _ in .allocate(capacity: fftSize / 2 + 1) }
        imag = (0..<channels).map { _ in .allocate(capacity: fftSize / 2 + 1) }
    }

    deinit {
        real.forEach { $0.deallocate() }
        imag.forEach { $0.deallocate() }
    }

    /// Centre frequency of bin `k` in Hz.
    @inline(__always) public func frequency(ofBin k: Int) -> Double { Double(k) * sampleRate / Double(fftSize) }

    /// Bin index nearest to `hz`.
    @inline(__always) public func bin(forFrequency hz: Double) -> Int {
        min(max(Int((hz * Double(fftSize) / sampleRate).rounded()), 0), binCount - 1)
    }

    /// Writes |X|² of `channel` into `power` (binCount values).
    public func power(channel: Int, into power: UnsafeMutablePointer<Float>) {
        var split = DSPSplitComplex(realp: real[channel], imagp: imag[channel])
        vDSP_zvmags(&split, 1, power, 1, vDSP_Length(binCount))
    }

    /// Multiplies every bin of `channel` by `gains` (binCount values).
    public func applyGains(channel: Int, _ gains: UnsafePointer<Float>) {
        vDSP_vmul(real[channel], 1, gains, 1, real[channel], 1, vDSP_Length(binCount))
        vDSP_vmul(imag[channel], 1, gains, 1, imag[channel], 1, vDSP_Length(binCount))
    }
}

/// Streaming weighted-overlap-add STFT for offline spectral effects.
///
/// Output is latency-compensated: the first sample emitted corresponds to the first input
/// sample, and after `finish` total output length equals total input length.
public final class STFTProcessor {
    public let fftSize: Int
    public let hopSize: Int
    public let channelCount: Int
    public let frame: SpectralFrame
    private let fft: RealFFT
    private let window: [Float]
    private let normalization: [Float]   // per-position 1 / Σw² over overlaps
    private var inBuf: [UnsafeMutablePointer<Float>]
    private var accum: [UnsafeMutablePointer<Float>]
    private let work: UnsafeMutablePointer<Float>
    private var inFill: Int
    private var toDrop: Int
    private var totalIn: Int64 = 0
    private var totalOut: Int64 = 0
    private var frameIndex = 0

    /// - Parameters:
    ///   - fftSize: power of two.
    ///   - overlap: analysis frames per `fftSize` (4 = 75 % overlap).
    public init(fftSize: Int, overlap: Int = 4, channelCount: Int, sampleRate: Double, window: WindowFunction = .hann) {
        self.fftSize = fftSize
        hopSize = max(fftSize / max(overlap, 1), 1)
        self.channelCount = channelCount
        fft = RealFFT(size: fftSize)
        self.window = window.make(size: fftSize)
        frame = SpectralFrame(channels: channelCount, fftSize: fftSize, sampleRate: sampleRate)
        var norm = [Float](repeating: 0, count: hopSize)
        for i in 0..<hopSize {
            var s: Float = 0
            var j = i
            while j < fftSize {
                s += self.window[j] * self.window[j]
                j += hopSize
            }
            norm[i] = s > 1e-9 ? 1 / s : 0
        }
        normalization = norm
        inBuf = (0..<channelCount).map { _ in
            let p = UnsafeMutablePointer<Float>.allocate(capacity: fftSize)
            p.initialize(repeating: 0, count: fftSize)
            return p
        }
        accum = (0..<channelCount).map { _ in
            let p = UnsafeMutablePointer<Float>.allocate(capacity: fftSize)
            p.initialize(repeating: 0, count: fftSize)
            return p
        }
        work = .allocate(capacity: fftSize)
        work.initialize(repeating: 0, count: fftSize)
        inFill = fftSize - hopSize
        toDrop = fftSize - hopSize
    }

    deinit {
        inBuf.forEach { $0.deallocate() }
        accum.forEach { $0.deallocate() }
        work.deallocate()
    }

    /// Latency in frames between input and resynthesized output (handled internally).
    public var latency: Int { fftSize - hopSize }

    /// Feeds a chunk; `spectral` is invoked once per hop with all channels' spectra.
    public func process(_ chunk: AudioChunk, into output: inout AudioOutput, _ spectral: (SpectralFrame) -> Void) {
        var pos = 0
        while pos < chunk.frameCount {
            let n = min(hopSize - (inFill - (fftSize - hopSize)), chunk.frameCount - pos)
            for c in 0..<channelCount {
                let src = chunk.channels[min(c, chunk.channels.count - 1)]
                (inBuf[c] + inFill).update(from: src.base + pos, count: n)
            }
            inFill += n
            pos += n
            totalIn += Int64(n)
            if inFill == fftSize { runFrame(into: &output, spectral) }
        }
    }

    /// Flushes buffered audio (zero-padding) so output length equals input length.
    public func finish(into output: inout AudioOutput, _ spectral: (SpectralFrame) -> Void) {
        while totalOut < totalIn {
            let n = fftSize - inFill
            for c in 0..<channelCount { (inBuf[c] + inFill).update(repeating: 0, count: n) }
            inFill = fftSize
            runFrame(into: &output, spectral)
        }
    }

    private func runFrame(into output: inout AudioOutput, _ spectral: (SpectralFrame) -> Void) {
        frame.index = frameIndex
        frame.centerFrame = Int64(frameIndex * hopSize) - Int64(fftSize - hopSize) + Int64(fftSize / 2)
        frameIndex += 1
        for c in 0..<channelCount {
            vDSP_vmul(inBuf[c], 1, window, 1, work, 1, vDSP_Length(fftSize))
            fft.forward(work, real: frame.real[c], imag: frame.imag[c])
        }
        spectral(frame)
        for c in 0..<channelCount {
            fft.inverse(real: frame.real[c], imag: frame.imag[c], output: work)
            vDSP_vmul(work, 1, window, 1, work, 1, vDSP_Length(fftSize))
            vDSP_vadd(accum[c], 1, work, 1, accum[c], 1, vDSP_Length(fftSize))
        }
        // Emit one hop.
        var emitStart = 0
        if toDrop > 0 {
            emitStart = min(toDrop, hopSize)
            toDrop -= emitStart
        }
        let remaining = Int(max(totalIn - totalOut, 0))
        let emitCount = min(hopSize - emitStart, remaining)
        if emitCount > 0 {
            for c in 0..<channelCount {
                vDSP_vmul(accum[c], 1, normalization, 1, work, 1, vDSP_Length(hopSize))
                output.append(channel: c, UnsafeBufferPointer(start: work + emitStart, count: emitCount))
            }
            totalOut += Int64(emitCount)
        }
        for c in 0..<channelCount {
            (accum[c]).update(from: accum[c] + hopSize, count: fftSize - hopSize)
            (accum[c] + fftSize - hopSize).update(repeating: 0, count: hopSize)
            (inBuf[c]).update(from: inBuf[c] + hopSize, count: fftSize - hopSize)
        }
        inFill = fftSize - hopSize
    }
}
