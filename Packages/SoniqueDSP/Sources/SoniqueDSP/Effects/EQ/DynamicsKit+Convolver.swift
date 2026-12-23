import Accelerate
import Foundation

extension DynamicsKit {
    /// Linear-phase FIR design by frequency sampling: the magnitude curve is sampled on a
    /// dense FFT grid with zero phase, inverse-transformed, truncated to `length` taps
    /// around t = 0 and shaped with a Blackman window (Audacity's Equalization approach).
    public static func designLinearPhaseFIR(length: Int, sampleRate: Double, magnitudeDB: (Double) -> Double) -> [Float] {
        let taps = max(length | 1, 1)
        let half = taps / 2
        let m = RealFFT.nextPowerOfTwo(max(4 * taps, 1024))
        let fft = RealFFT(size: m)
        let bins = m / 2 + 1
        var re = [Float](repeating: 0, count: bins)
        let im = [Float](repeating: 0, count: bins)
        for k in 0..<bins {
            let f = Double(k) * sampleRate / Double(m)
            re[k] = Float(pow(10, magnitudeDB(f) / 20))
        }
        var impulse = [Float](repeating: 0, count: m)
        fft.inverse(real: re, imag: im, output: &impulse)
        var h = [Float](repeating: 0, count: taps)
        let denom = Double(max(taps - 1, 1))
        for i in 0..<taps {
            let n = i - half
            let w = taps == 1 ? 1 : 0.42 - 0.5 * cos(2 * .pi * Double(i) / denom) + 0.08 * cos(4 * .pi * Double(i) / denom)
            h[i] = impulse[(n + m) % m] * Float(w)
        }
        return h
    }

    /// Uniformly partitioned overlap-save FFT convolution for real-time FIR filtering.
    ///
    /// Every buffer is allocated at init; `process` never allocates. Kernels are replaced
    /// lock-free through a `SlotExchange` (design on any thread, switch on the next
    /// partition). Latency is `partitionSize` samples plus the kernel's own delay.
    public final class PartitionedConvolver: @unchecked Sendable {
        public let partitionSize: Int
        public let maximumTaps: Int
        public let channelCount: Int
        private let partitions: Int
        private let bins: Int
        private let fft: RealFFT
        private let exchange = SlotExchange()
        // Kernel spectra: [slot][partition][bin] for re and im.
        private let kernelRe: UnsafeMutablePointer<Float>
        private let kernelIm: UnsafeMutablePointer<Float>
        private let activeRange: UnsafeMutablePointer<Int>   // per slot: first, last partition
        // Per channel state.
        private let timeBuf: UnsafeMutablePointer<Float>     // [channel][2P]
        private let spectraRe: UnsafeMutablePointer<Float>   // [channel][partition][bin]
        private let spectraIm: UnsafeMutablePointer<Float>
        private let outBuf: UnsafeMutablePointer<Float>      // [channel][P]
        private let accRe: UnsafeMutablePointer<Float>
        private let accIm: UnsafeMutablePointer<Float>
        private let work: UnsafeMutablePointer<Float>
        private var head = 0
        private var fill = 0

        public init(maximumTaps: Int, channelCount: Int, partitionSize: Int = 256) {
            self.partitionSize = RealFFT.nextPowerOfTwo(max(partitionSize, 16))
            self.maximumTaps = max(maximumTaps, 1)
            self.channelCount = max(channelCount, 1)
            let p = self.partitionSize
            partitions = (self.maximumTaps + p - 1) / p
            bins = p + 1
            fft = RealFFT(size: 2 * p)
            func alloc(_ n: Int) -> UnsafeMutablePointer<Float> {
                let ptr = UnsafeMutablePointer<Float>.allocate(capacity: n)
                ptr.initialize(repeating: 0, count: n)
                return ptr
            }
            kernelRe = alloc(2 * partitions * bins)
            kernelIm = alloc(2 * partitions * bins)
            activeRange = .allocate(capacity: 4)
            activeRange.initialize(repeating: 0, count: 4)
            timeBuf = alloc(self.channelCount * 2 * p)
            spectraRe = alloc(self.channelCount * partitions * bins)
            spectraIm = alloc(self.channelCount * partitions * bins)
            outBuf = alloc(self.channelCount * p)
            accRe = alloc(bins)
            accIm = alloc(bins)
            work = alloc(2 * p)
            // Start as an identity (unit impulse at tap 0).
            var identity = [Float](repeating: 0, count: 1)
            identity[0] = 1
            setKernel(identity)
            _ = exchange.readerSlot()
        }

        deinit {
            kernelRe.deallocate(); kernelIm.deallocate(); activeRange.deallocate()
            timeBuf.deallocate(); spectraRe.deallocate(); spectraIm.deallocate()
            outBuf.deallocate(); accRe.deallocate(); accIm.deallocate(); work.deallocate()
        }

        /// Total delay through the convolver for a kernel whose main tap is `kernelDelay`.
        public func latency(kernelDelay: Int) -> Int { partitionSize + kernelDelay }

        /// Installs a new kernel (≤ `maximumTaps`). Call from any non-audio thread.
        public func setKernel(_ taps: [Float]) {
            let p = partitionSize
            let count = min(taps.count, maximumTaps)
            // Partition FFTs are computed outside the slot write so the audio thread's
            // switch-over waits on nothing but the copy.
            var re = [Float](repeating: 0, count: partitions * bins)
            var im = [Float](repeating: 0, count: partitions * bins)
            var first = partitions, last = -1
            let designFFT = RealFFT(size: 2 * p)
            var block = [Float](repeating: 0, count: 2 * p)
            for k in 0..<partitions {
                let start = k * p
                guard start < count else { break }
                let n = min(p, count - start)
                var nonZero = false
                for i in 0..<(2 * p) { block[i] = 0 }
                for i in 0..<n {
                    block[i] = taps[start + i]
                    if taps[start + i] != 0 { nonZero = true }
                }
                guard nonZero else { continue }
                first = min(first, k)
                last = max(last, k)
                re.withMutableBase { r in
                    im.withMutableBase { m in designFFT.forward(block, real: r + k * bins, imag: m + k * bins) }
                }
            }
            exchange.write { slot in
                let off = slot * partitions * bins
                re.withBase { (kernelRe + off).update(from: $0, count: partitions * bins) }
                im.withBase { (kernelIm + off).update(from: $0, count: partitions * bins) }
                activeRange[slot * 2] = first
                activeRange[slot * 2 + 1] = last
            }
        }

        /// Clears all signal history (not the kernel).
        public func reset() {
            let p = partitionSize
            timeBuf.update(repeating: 0, count: channelCount * 2 * p)
            spectraRe.update(repeating: 0, count: channelCount * partitions * bins)
            spectraIm.update(repeating: 0, count: channelCount * partitions * bins)
            outBuf.update(repeating: 0, count: channelCount * p)
            head = 0
            fill = 0
        }

        /// Filters `frameCount` samples of every channel in place. Real-time safe.
        public func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount count: Int, frameCount: Int) {
            let p = partitionSize
            let chans = min(count, channelCount)
            var done = 0
            while done < frameCount {
                let n = min(p - fill, frameCount - done)
                for c in 0..<chans {
                    let io = channels[c] + done
                    let tb = timeBuf + c * 2 * p + p + fill
                    tb.update(from: io, count: n)
                    io.update(from: outBuf + c * p + fill, count: n)
                }
                fill += n
                done += n
                if fill == p {
                    computeBlock(channels: chans)
                    fill = 0
                }
            }
        }

        private func computeBlock(channels chans: Int) {
            let p = partitionSize
            let slot = exchange.readerSlot()
            let first = activeRange[slot * 2], last = activeRange[slot * 2 + 1]
            head = (head + partitions - 1) % partitions
            for c in 0..<chans {
                let tb = timeBuf + c * 2 * p
                let specRe = spectraRe + c * partitions * bins
                let specIm = spectraIm + c * partitions * bins
                fft.forward(tb, real: specRe + head * bins, imag: specIm + head * bins)
                accRe.update(repeating: 0, count: bins)
                accIm.update(repeating: 0, count: bins)
                var acc = DSPSplitComplex(realp: accRe, imagp: accIm)
                if last >= first {
                    for k in first...last {
                        let x = (head + k) % partitions
                        var xs = DSPSplitComplex(realp: specRe + x * bins, imagp: specIm + x * bins)
                        let kOff = (slot * partitions + k) * bins
                        var hs = DSPSplitComplex(realp: kernelRe + kOff, imagp: kernelIm + kOff)
                        vDSP_zvma(&xs, 1, &hs, 1, &acc, 1, &acc, 1, vDSP_Length(bins))
                    }
                }
                fft.inverse(real: accRe, imag: accIm, output: work)
                (outBuf + c * p).update(from: work + p, count: p)
                // Slide the input window: the newest block becomes the previous one.
                tb.update(from: tb + p, count: p)
            }
        }
    }
}
