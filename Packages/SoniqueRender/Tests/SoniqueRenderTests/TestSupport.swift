import Foundation
import SoniqueCore
@testable import SoniqueRender

/// Deterministic test signals.
enum TestSignal {
    /// Uniform noise in [-amp, amp] from a 32-bit LCG.
    static func noise(_ n: Int, seed: UInt32 = 1, amp: Float = 1) -> [Float] {
        var s = seed
        return (0..<n).map { _ in
            s = s &* 1_664_525 &+ 1_013_904_223
            return (Float(s >> 8) / Float(1 << 24) * 2 - 1) * amp
        }
    }

    static func sine(_ n: Int, freq: Double, rate: Double = 48_000, amp: Float = 1, phase: Double = 0) -> [Float] {
        (0..<n).map { amp * Float(sin(2 * .pi * freq * Double($0) / rate + phase)) }
    }

    /// Monotonic ramp: sample i = i / n.
    static func ramp(_ n: Int) -> [Float] { (0..<n).map { Float($0) / Float(n) } }
}

extension Clip {
    /// A clip with a render cache attached (the cache's memberwise init is internal to Core).
    func withRenderCache(channels: [SampleSequence], projectRate: Double) throws -> Clip {
        let enc = JSONEncoder()
        let chans = try JSONSerialization.jsonObject(with: enc.encode(channels))
        let obj: [String: Any] = ["key": renderKey(projectRate: projectRate), "channels": chans, "sampleRate": projectRate]
        let data = try JSONSerialization.data(withJSONObject: obj)
        var c = self
        c.renderCache = try JSONDecoder().decode(ClipRenderCache.self, from: data)
        return c
    }
}

/// Brute-force min/max/RMS.
func bruteStats(_ a: ArraySlice<Float>) -> (min: Float, max: Float, rms: Float) {
    guard let mn = a.min(), let mx = a.max() else { return (0, 0, 0) }
    let sq = a.reduce(0.0) { $0 + Double($1) * Double($1) }
    return (mn, mx, Float((sq / Double(a.count)).squareRoot()))
}

func approx(_ a: Float, _ b: Float, rel: Float = 1e-4, abs tol: Float = 1e-6) -> Bool {
    Swift.abs(a - b) <= max(tol, rel * max(Swift.abs(a), Swift.abs(b)))
}

#if DEBUG
let isReleaseBuild = false
#else
let isReleaseBuild = true
#endif
