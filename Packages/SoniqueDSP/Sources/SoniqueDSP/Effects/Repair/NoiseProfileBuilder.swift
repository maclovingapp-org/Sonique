import Accelerate
import Foundation

/// "Get Noise Profile": accumulates the spectrum of a noise-only selection into a
/// `NoiseProfile` for Noise Reduction.
///
/// Uses the same analysis as the reduction pass (Hann window, 2048-point FFT, 75 %
/// overlap by default) so profile power and signal power are directly comparable. Every
/// channel's windows contribute to one shared profile, as in Audacity.
public final class NoiseProfileBuilder {
    public let sampleRate: Double
    public let fftSize: Int
    public let hopSize: Int
    private let fft: RealFFT
    private let window: [Float]
    private var buffers: [[Float]] = []
    private var fills: [Int] = []
    private var sums: [Double]
    private var peaks: [Float]
    private var power: [Float]
    private var work: [Float]
    /// Complete analysis windows accumulated so far (over all channels).
    public private(set) var windowCount = 0

    /// - Parameters:
    ///   - fftSize: power of two (256…16384).
    ///   - overlap: windows per `fftSize` (4 = 75 % overlap).
    public init(sampleRate: Double, fftSize: Int = 2048, overlap: Int = 4) {
        self.sampleRate = sampleRate
        self.fftSize = min(max(RealFFT.nextPowerOfTwo(fftSize), 256), 16_384)
        hopSize = max(self.fftSize / max(overlap, 1), 1)
        fft = RealFFT(size: self.fftSize)
        window = WindowFunction.hann.make(size: self.fftSize)
        let bins = self.fftSize / 2 + 1
        sums = Array(repeating: 0, count: bins)
        peaks = Array(repeating: 0, count: bins)
        power = Array(repeating: 0, count: bins)
        work = Array(repeating: 0, count: self.fftSize)
    }

    /// Adds a chunk of noise (all channels).
    public func add(_ chunk: AudioChunk) {
        for (c, ch) in chunk.channels.enumerated() {
            add(UnsafeBufferPointer(rebasing: ch[0..<min(chunk.frameCount, ch.count)]), channel: c)
        }
    }

    /// Adds samples of one channel.
    public func add(_ samples: UnsafeBufferPointer<Float>, channel: Int) {
        while buffers.count <= channel {
            buffers.append([Float](repeating: 0, count: fftSize))
            fills.append(0)
        }
        var pos = 0
        while pos < samples.count {
            let n = min(fftSize - fills[channel], samples.count - pos)
            buffers[channel].withMutableBase { b in (b + fills[channel]).update(from: samples.base + pos, count: n) }
            fills[channel] += n
            pos += n
            if fills[channel] == fftSize {
                accumulate(channel)
                buffers[channel].withMutableBase { b in b.update(from: b + hopSize, count: fftSize - hopSize) }
                fills[channel] = fftSize - hopSize
            }
        }
    }

    private func accumulate(_ channel: Int) {
        let bins = fftSize / 2 + 1
        buffers[channel].withBase { b in
            window.withBase { w in
                work.withMutableBase { vDSP_vmul(b, 1, w, 1, $0, 1, vDSP_Length(fftSize)) }
            }
        }
        work.withBase { x in power.withMutableBase { fft.powerSpectrum(x, into: $0) } }
        for k in 0..<bins {
            sums[k] += Double(power[k])
            peaks[k] = max(peaks[k], power[k])
        }
        windowCount += 1
    }

    /// The profile, or nil when fewer than one full window was supplied.
    public func makeProfile() -> NoiseProfile? {
        guard windowCount > 0 else { return nil }
        let mean = sums.map { Float($0 / Double(windowCount)) }
        return NoiseProfile(sampleRate: sampleRate, fftSize: fftSize, meanPower: mean, peakPower: peaks, frameCount: windowCount)
    }

    /// Convenience: profile of whole planar buffers.
    public static func profile(of channels: [[Float]], sampleRate: Double, fftSize: Int = 2048) -> NoiseProfile? {
        let b = NoiseProfileBuilder(sampleRate: sampleRate, fftSize: fftSize)
        for (c, ch) in channels.enumerated() {
            ch.withUnsafeBufferPointer { b.add($0, channel: c) }
        }
        return b.makeProfile()
    }
}
