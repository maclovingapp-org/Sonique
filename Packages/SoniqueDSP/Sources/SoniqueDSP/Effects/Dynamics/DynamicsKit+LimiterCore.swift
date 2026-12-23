import Foundation

extension DynamicsKit {
    /// Stores a parameter set into an atomic bank in `specs` order (clamped, defaults filled).
    static func store(_ parameters: EffectParameters, specs: [ParamSpec], into bank: AtomicParameterBank) {
        let p = parameters.normalized(for: specs)
        for (i, s) in specs.enumerated() where i < bank.count {
            bank.store(i, p.number(s.id, s.defaultValue.number ?? 0))
        }
    }

    /// Allocates a zeroed buffer of `count` floats.
    static func allocateZeroed<T: Numeric>(_ type: T.Type, _ count: Int) -> UnsafeMutablePointer<T> {
        let p = UnsafeMutablePointer<T>.allocate(capacity: max(count, 1))
        p.initialize(repeating: 0, count: max(count, 1))
        return p
    }

    /// 4× oversampled inter-sample peak estimation for several channels (12-tap
    /// windowed-sinc polyphase interpolation). `push` returns the peak around the sample
    /// pushed `TruePeakEstimator.delay` samples earlier. Real-time safe after init.
    final class TruePeakEstimator {
        static let delay = 6
        static let taps = 12
        private let channels: Int
        private let kernel: UnsafeMutablePointer<Double>    // 3 phases × 12 taps
        private let history: UnsafeMutablePointer<Double>   // [channel][16]
        private let previous: UnsafeMutablePointer<Double>  // [channel]
        private let positions: UnsafeMutablePointer<Int>    // [channel]

        init(channels: Int) {
            self.channels = max(channels, 1)
            kernel = allocateZeroed(Double.self, 3 * TruePeakEstimator.taps)
            history = allocateZeroed(Double.self, self.channels * 16)
            previous = allocateZeroed(Double.self, self.channels)
            positions = allocateZeroed(Int.self, self.channels)
            for phase in 0..<3 {
                let t = Double(phase + 1) / 4
                for j in 0..<TruePeakEstimator.taps {
                    let u = t - Double(j - (TruePeakEstimator.taps / 2 - 1))   // offsets −5…6 around m
                    let sinc = u == 0 ? 1 : sin(Double.pi * u) / (Double.pi * u)
                    let w = abs(u) < 6.5 ? pow(cos(Double.pi * u / 13), 2) : 0
                    kernel[phase * TruePeakEstimator.taps + j] = sinc * w
                }
            }
        }

        deinit {
            kernel.deallocate(); history.deallocate(); previous.deallocate(); positions.deallocate()
        }

        func reset() {
            history.update(repeating: 0, count: channels * 16)
            previous.update(repeating: 0, count: channels)
            positions.update(repeating: 0, count: channels)
        }

        /// Pushes x[n] of `channel`; returns the true-peak level around sample n − 6.
        @inline(__always)
        func push(_ x: Float, channel c: Int) -> Double {
            let h = history + c * 16
            let pos = positions[c]
            h[pos & 15] = Double(x)
            positions[c] = pos &+ 1
            // Newest sample is n = pos; interval m = n − 6 uses taps m−5 … m+6.
            let m = pos - TruePeakEstimator.delay
            var peak = abs(h[m & 15])
            for phase in 0..<3 {
                var s = 0.0
                let row = kernel + phase * TruePeakEstimator.taps
                for j in 0..<TruePeakEstimator.taps { s += row[j] * h[(m - 5 + j) & 15] }
                peak = max(peak, abs(s))
            }
            let level = max(peak, previous[c])
            previous[c] = peak
            return level
        }
    }

    /// Stereo-linked look-ahead brick-wall limiter core.
    ///
    /// Gain is the sliding-window minimum of the required gain, released exponentially and
    /// then box-filtered over the same window, with the audio delayed by window − 1 samples:
    /// every output sample is guaranteed to stay under the curve's ceiling.
    final class LimiterCore {
        let maxChannels: Int
        let maxWindow: Int
        private let ringSize: Int
        private let ring: UnsafeMutablePointer<Float>          // [channel][ringSize]
        private let dequeValue: UnsafeMutablePointer<Double>
        private let dequeIndex: UnsafeMutablePointer<Int>
        private let box: UnsafeMutablePointer<Double>
        private let estimator: TruePeakEstimator
        private var dequeHead = 0, dequeCount = 0
        private var boxPos = 0
        private var boxSum = 0.0
        private var smoothed = 1.0
        private var sampleIndex = 0
        private var writePos = 0
        private(set) var window = 1
        private(set) var truePeak = false

        init(maxChannels: Int, maxWindow: Int) {
            self.maxChannels = max(maxChannels, 1)
            self.maxWindow = max(maxWindow, 1)
            ringSize = RealFFT.nextPowerOfTwo(self.maxWindow + TruePeakEstimator.delay + 2)
            ring = allocateZeroed(Float.self, self.maxChannels * ringSize)
            dequeValue = allocateZeroed(Double.self, self.maxWindow)
            dequeIndex = allocateZeroed(Int.self, self.maxWindow)
            box = allocateZeroed(Double.self, self.maxWindow)
            estimator = TruePeakEstimator(channels: self.maxChannels)
            reset()
        }

        deinit {
            ring.deallocate(); dequeValue.deallocate(); dequeIndex.deallocate(); box.deallocate()
        }

        /// Frames of delay for the current configuration.
        var latency: Int { window - 1 + (truePeak ? TruePeakEstimator.delay : 0) }

        static func latency(window: Int, truePeak: Bool) -> Int { max(window, 1) - 1 + (truePeak ? TruePeakEstimator.delay : 0) }

        func reset() {
            ring.update(repeating: 0, count: maxChannels * ringSize)
            estimator.reset()
            dequeHead = 0
            dequeCount = 0
            for i in 0..<maxWindow { box[i] = 1 }
            boxSum = Double(window)
            boxPos = 0
            smoothed = 1
            sampleIndex = 0
            writePos = 0
        }

        /// Changes the look-ahead window / detection mode (clears state when it changes).
        func configure(window w: Int, truePeak tp: Bool) {
            let nw = min(max(w, 1), maxWindow)
            guard nw != window || tp != truePeak else { return }
            window = nw
            truePeak = tp
            reset()
        }

        /// Limits `frameCount` frames in place. `requiredGain` maps a linear peak level to the
        /// linear gain that brings it under the ceiling (≤ 1).
        @inline(__always)
        func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int,
                     release: Double, makeup: Float, requiredGain: (Double) -> Double) {
            let chans = min(channelCount, maxChannels)
            let delay = latency
            let mask = ringSize - 1
            let invWindow = 1 / Double(window)
            for i in 0..<frameCount {
                var level = 0.0
                for c in 0..<chans {
                    let x = channels[c][i]
                    ring[c * ringSize + writePos] = x
                    level = max(level, truePeak ? estimator.push(x, channel: c) : Double(abs(x)))
                }
                let g = requiredGain(level)
                // Sliding-window minimum (monotonic deque).
                while dequeCount > 0 && dequeValue[(dequeHead + dequeCount - 1) % maxWindow] >= g { dequeCount -= 1 }
                let slot = (dequeHead + dequeCount) % maxWindow
                dequeValue[slot] = g
                dequeIndex[slot] = sampleIndex
                dequeCount += 1
                while dequeIndex[dequeHead] <= sampleIndex - window {
                    dequeHead = (dequeHead + 1) % maxWindow
                    dequeCount -= 1
                }
                let held = dequeValue[dequeHead]
                smoothed = min(held, 1 - (1 - smoothed) * release)
                boxSum += smoothed - box[boxPos]
                box[boxPos] = smoothed
                boxPos += 1
                if boxPos == window { boxPos = 0 }
                let gain = Float(min(boxSum * invWindow, 1)) * makeup
                let readPos = (writePos - delay) & mask
                for c in 0..<chans {
                    channels[c][i] = ring[c * ringSize + readPos] * gain
                }
                writePos = (writePos + 1) & mask
                sampleIndex &+= 1
            }
            // Re-sum the box occasionally so rounding never accumulates.
            if sampleIndex & 0xFFFF < frameCount {
                var s = 0.0
                for k in 0..<window { s += box[k] }
                boxSum = s
            }
        }
    }
}
