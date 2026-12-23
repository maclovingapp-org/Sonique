import Foundation

extension Distortion {
    /// Audacity's distortion types, in menu order.
    public enum Kind: Int, CaseIterable, Sendable {
        case hardClip, softClip, softOverdrive, mediumOverdrive, hardOverdrive, cubic, evenHarmonics
        case expandCompress, leveller, rectifier, hardLimiter

        public static let names = [
            "Hard Clipping", "Soft Clipping", "Soft Overdrive", "Medium Overdrive", "Hard Overdrive",
            "Cubic Curve (odd harmonics)", "Even Harmonics", "Expand and Compress", "Leveller",
            "Rectifier Distortion", "Hard Limiter 1413",
        ]
    }

    /// The numeric settings that define a transfer table.
    struct Settings: Equatable {
        var kind: Kind
        var thresholdDB: Double
        var noiseFloorDB: Double
        var param1: Double
        var param2: Double
        var repeats: Int
    }

    /// Transfer table over x ∈ [−1, 1] (`steps` on each side), as in Audacity's
    /// EffectDistortion::MakeTable. Returns the make-up gain used by the clipping types.
    enum Table {
        static let steps = 1024
        static let size = 2 * steps + 1

        static func build(_ s: Settings, into t: UnsafeMutablePointer<Double>) -> Double {
            let threshold = Decibels.toLinear(s.thresholdDB)
            let steps = Double(Self.steps)
            switch s.kind {
            case .hardClip, .hardLimiter:
                let low = 1 - threshold, high = 1 + threshold
                for n in 0..<size {
                    let x = Double(n)
                    t[n] = x < steps * low ? -threshold : (x > steps * high ? threshold : x / steps - 1)
                }
                return 1 / max(threshold, 1e-9)
            case .softClip:
                let limit = 1 + threshold
                let amount = pow(2.0, 7.0 * s.param1 / 100)
                let peak = logCurve(threshold, 1, amount)
                t[Self.steps] = 0
                for n in Self.steps..<size {
                    let x = Double(n)
                    t[n] = x < steps * limit ? x / steps - 1 : logCurve(threshold, x / steps - 1, amount)
                }
                copyHalf(t)
                return 1 / max(peak, 1e-9)
            case .softOverdrive:
                iterated(s.param1, t) { sin($0 * Double.pi / 2) }
            case .expandCompress:
                iterated(s.param1, t) { (1 + sin($0 * Double.pi - Double.pi / 2)) / 2 }
            case .mediumOverdrive:
                let amount = min(0.999, Decibels.toLinear(-s.param1))
                let scale = -1 / (1 - amount)
                for n in Self.steps..<size {
                    let lin = Double(n) / steps
                    t[n] = scale * (exp((lin - 1) * log(amount)) - 1)
                }
                copyHalf(t)
            case .hardOverdrive:
                let amount = s.param1
                for n in Self.steps..<size {
                    let lin = Double(n - Self.steps) / steps
                    t[n] = amount == 0 ? lin : log(1 + amount * lin) / log(1 + amount)
                }
                copyHalf(t)
            case .cubic:
                buildCubic(s, t)
            case .evenHarmonics:
                let amount = s.param1 / -100
                let c = max(0.001, s.param2) / 10
                for n in 0..<size {
                    let x = Double(n) / steps - 1
                    t[n] = (1 + amount) * x - x * (amount / tanh(c)) * tanh(c * x)
                }
            case .leveller:
                buildLeveller(s, t)
            case .rectifier:
                let amount = s.param1 / 50 - 1
                for n in 0...Self.steps { t[Self.steps + n] = Double(n) / steps }
                for n in 1...Self.steps { t[Self.steps - n] = Double(n) / steps * amount }
            }
            return 1
        }

        private static func logCurve(_ threshold: Double, _ value: Double, _ ratio: Double) -> Double {
            threshold + (exp(ratio * (threshold - value)) - 1) / -ratio
        }

        private static func copyHalf(_ t: UnsafeMutablePointer<Double>) {
            for n in 0..<steps { t[n] = -t[size - 1 - n] }
        }

        /// Soft overdrive / expand-compress: `param1 / 20` passes of a shaping function,
        /// the fractional part blended linearly.
        private static func iterated(_ param1: Double, _ t: UnsafeMutablePointer<Double>, _ f: (Double) -> Double) {
            let iterations = Int(floor(param1 / 20))
            let fraction = param1 / 20 - Double(iterations)
            for n in steps..<size {
                var v = Double(n - steps) / Double(steps)
                for _ in 0..<iterations { v = f(v) }
                v += (f(v) - v) * fraction
                t[n] = v
            }
            copyHalf(t)
        }

        private static func buildCubic(_ s: Settings, _ t: UnsafeMutablePointer<Double>) {
            let amount = s.param1 * 3.0.squareRoot() / 100
            func cubic(_ x: Double) -> Double { s.param1 == 0 ? x : x - x * x * x / 3 }
            guard amount != 0 else {
                for n in 0..<size { t[n] = Double(n) / Double(steps) - 1 }
                return
            }
            let gain = 1 / cubic(min(amount, 1))
            let step = amount / Double(steps)
            var x = -amount
            for n in 0..<size {
                var v = gain * cubic(x)
                for _ in 0..<s.repeats { v = gain * cubic(v * amount) }
                t[n] = v
                x += step
            }
        }

        private static func buildLeveller(_ s: Settings, _ t: UnsafeMutablePointer<Double>) {
            // Runs on the audio thread when parameters change: stack storage only.
            withUnsafeTemporaryAllocation(of: Double.self, capacity: 18) { storage in
                leveller(s, t, factors: storage.base, limits: storage.base + 6, addOn: storage.base + 12)
            }
        }

        private static func leveller(_ s: Settings, _ t: UnsafeMutablePointer<Double>, factors: UnsafeMutablePointer<Double>,
                                     limits: UnsafeMutablePointer<Double>, addOn: UnsafeMutablePointer<Double>) {
            let fractional = s.param1 / 100
            factors[0] = 0.8; factors[1] = 1; factors[2] = 1.2; factors[3] = 1.2; factors[4] = 1; factors[5] = 0.8
            limits[0] = 0.0001; limits[1] = Decibels.toLinear(s.noiseFloorDB); limits[2] = 0.1
            limits[3] = 0.3; limits[4] = 0.5; limits[5] = 1
            addOn[0] = 0
            for i in 0..<5 { addOn[i + 1] = addOn[i] + limits[i] * (factors[i] - factors[i + 1]) }
            func index(_ v: Double) -> Int {
                var idx = 5
                var i = 5
                while i >= 0 && v < limits[i] {
                    idx = i
                    i -= 1
                }
                return idx
            }
            for n in steps..<size {
                var v = Double(n - steps) / Double(steps)
                for _ in 0..<s.repeats {
                    let i = index(v)
                    v = v * factors[i] + addOn[i]
                }
                let i = index(v)
                v += fractional * ((v * factors[i] + addOn[i]) - v)
                t[n] = v
            }
            copyHalf(t)
        }

        /// Table lookup with linear interpolation (Audacity's WaveShaper, including the hard
        /// clip "Drive" pre-gain).
        @inline(__always)
        static func shape(_ sample: Float, kind: Kind, param1: Double, _ t: UnsafePointer<Double>) -> Double {
            var x = Double(sample)
            if kind == .hardClip { x *= 1 + param1 / 100 }
            var index = Int(floor(x * Double(steps))) + steps
            index = max(min(index, 2 * steps - 1), 0)
            let offset = min(max((1 + x) * Double(steps) - Double(index), 0), 1)
            return t[index] + (t[index + 1] - t[index]) * offset
        }
    }
}
