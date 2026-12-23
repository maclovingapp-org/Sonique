import Foundation

extension CreativeKit {
    /// Freeverb-style reverberator as used by SoX / Audacity's Reverb: 8 damped feedback
    /// combs in parallel, 4 series all-passes, then one-pole high-pass (tone low) and
    /// low-pass (tone high). Buffers are sized for the largest room so parameters can change
    /// on the audio thread without allocation.
    struct FilterArray {
        static let combLengths = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617]
        static let allpassLengths = [225, 341, 441, 556]
        static let stereoAdjust = 12.0

        private let combs: UnsafeMutablePointer<RawBuffer>
        private let allpasses: UnsafeMutablePointer<RawBuffer>
        private let combSize: UnsafeMutablePointer<Int>
        private let combIndex: UnsafeMutablePointer<Int>
        private let combStore: UnsafeMutablePointer<Float>
        private let allpassSize: UnsafeMutablePointer<Int>
        private let allpassIndex: UnsafeMutablePointer<Int>
        // One-pole filters: [0] low-pass, [1] high-pass.
        private let pole: UnsafeMutablePointer<Double>   // b0, b1, a1 × 2
        private let poleState: UnsafeMutablePointer<Double>   // i1, o1 × 2

        init(sampleRate: Double) {
            let r = sampleRate / 44_100
            combs = .allocate(capacity: 8)
            allpasses = .allocate(capacity: 4)
            for (i, n) in Self.combLengths.enumerated() { (combs + i).initialize(to: RawBuffer(capacity: Int(r * (Double(n) + Self.stereoAdjust)) + 4)) }
            for (i, n) in Self.allpassLengths.enumerated() { (allpasses + i).initialize(to: RawBuffer(capacity: Int(r * (Double(n) + Self.stereoAdjust)) + 4)) }
            combSize = .allocate(capacity: 8)
            combIndex = .allocate(capacity: 8)
            combStore = .allocate(capacity: 8)
            allpassSize = .allocate(capacity: 4)
            allpassIndex = .allocate(capacity: 4)
            pole = .allocate(capacity: 6)
            poleState = .allocate(capacity: 4)
            combSize.initialize(repeating: 1, count: 8)
            combIndex.initialize(repeating: 0, count: 8)
            combStore.initialize(repeating: 0, count: 8)
            allpassSize.initialize(repeating: 1, count: 4)
            allpassIndex.initialize(repeating: 0, count: 4)
            pole.initialize(repeating: 0, count: 6)
            poleState.initialize(repeating: 0, count: 4)
        }

        func free() {
            for i in 0..<8 { combs[i].free() }
            for i in 0..<4 { allpasses[i].free() }
            combs.deinitialize(count: 8)
            allpasses.deinitialize(count: 4)
            combs.deallocate()
            allpasses.deallocate()
            combSize.deallocate()
            combIndex.deallocate()
            combStore.deallocate()
            allpassSize.deallocate()
            allpassIndex.deallocate()
            pole.deallocate()
            poleState.deallocate()
        }

        func clear() {
            for i in 0..<8 { combs[i].clear() }
            for i in 0..<4 { allpasses[i].clear() }
            combIndex.update(repeating: 0, count: 8)
            combStore.update(repeating: 0, count: 8)
            allpassIndex.update(repeating: 0, count: 4)
            poleState.update(repeating: 0, count: 4)
        }

        /// SoX `filter_array_create` sizing (alternating ± stereo offset) plus the tone filters.
        func configure(sampleRate: Double, scale: Double, offset: Double, highPassHz: Double, lowPassHz: Double) {
            let r = sampleRate / 44_100
            var o = offset
            for i in 0..<8 {
                combSize[i] = min(max(Int(scale * r * (Double(Self.combLengths[i]) + Self.stereoAdjust * o) + 0.5), 1), combs[i].capacity)
                if combIndex[i] >= combSize[i] { combIndex[i] = 0 }
                o = -o
            }
            for i in 0..<4 {
                allpassSize[i] = min(max(Int(r * (Double(Self.allpassLengths[i]) + Self.stereoAdjust * o) + 0.5), 1), allpasses[i].capacity)
                if allpassIndex[i] >= allpassSize[i] { allpassIndex[i] = 0 }
                o = -o
            }
            // Low-pass: analogue s + 1. High-pass: s / (s + 1).
            let aL = -exp(-2 * Double.pi * lowPassHz / sampleRate)
            pole[0] = 1 + aL; pole[1] = 0; pole[2] = aL
            let aH = -exp(-2 * Double.pi * highPassHz / sampleRate)
            pole[3] = (1 - aH) / 2; pole[4] = -pole[3]; pole[5] = aH
        }

        /// Longest comb delay in frames (for tail estimates).
        var longestComb: Int { (0..<8).map { combSize[$0] }.max() ?? 1 }

        @inline(__always)
        func tick(_ input: Float, feedback: Float, damping: Float) -> Float {
            var out: Float = 0
            for i in 0..<8 {
                let buf = combs[i].pointer
                let idx = combIndex[i]
                let y = buf[idx]
                var store = y + (combStore[i] - y) * damping
                if abs(store) < 1e-25 { store = 0 }
                combStore[i] = store
                buf[idx] = input + store * feedback
                combIndex[i] = idx + 1 == combSize[i] ? 0 : idx + 1
                out += y
            }
            for i in 0..<4 {
                let buf = allpasses[i].pointer
                let idx = allpassIndex[i]
                let y = buf[idx]
                buf[idx] = out + y * 0.5
                allpassIndex[i] = idx + 1 == allpassSize[i] ? 0 : idx + 1
                out = y - out
            }
            for f in 0..<2 {
                let x = Double(out)
                let o = x * pole[3 * f] + poleState[2 * f] * pole[3 * f + 1] - poleState[2 * f + 1] * pole[3 * f + 2]
                poleState[2 * f] = x
                poleState[2 * f + 1] = abs(o) < 1e-25 ? 0 : o
                out = Float(o)
            }
            return out
        }
    }
}
