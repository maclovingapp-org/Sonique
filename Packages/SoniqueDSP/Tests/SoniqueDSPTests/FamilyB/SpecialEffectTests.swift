import Foundation
import Testing
@testable import SoniqueDSP

@Suite struct SpecialEffectTests {
    let x = FB.noise(count: 30_001, amplitude: 0.3)
    let z = FB.noise(count: 30_001, amplitude: 0.3, seed: 99)

    @Test func reverseTwiceIsIdentity() throws {
        let once = try FB.apply("sonique.reverse", [x, z], chunk: 777)
        #expect(once[0].first == x.last && once[1].last == z.first)
        let twice = try FB.apply("sonique.reverse", once)
        #expect(twice[0] == x && twice[1] == z)
    }

    @Test func invertTwiceIsIdentityAndCancels() throws {
        let inv = try FB.apply("sonique.invert", [x], chunk: 1_000)
        let back = try FB.apply("sonique.invert", inv)
        #expect(back[0] == x)
        #expect(zip(inv[0], x).allSatisfy { $0 + $1 == 0 })
    }

    @Test func repeatLength() throws {
        let y = try FB.apply("sonique.repeat", [x, z], ["count": 3])
        #expect(y[0].count == 4 * x.count && y[1].count == 4 * x.count)
        #expect(Array(y[0][(3 * x.count)...]) == x)
    }

    @Test func truncateSilenceShortensGapToTarget() throws {
        let tone = FB.sine(440, seconds: 1, amplitude: 0.5)
        let signal = tone + [Float](repeating: 0, count: 3 * 48_000) + tone
        let y = try FB.apply("sonique.truncateSilence", [signal, signal], ["threshold": -40, "minimum": 0.5, "truncateTo": 0.5])
        // ±2 frames: the sine's zero samples at the tone edges also count as silence.
        #expect(abs(y[0].count - Int(2.5 * 48_000)) <= 2, "\(y[0].count)")
        // Compress mode: 0.5 + (3 − 0.5) × 50 % = 1.75 s gap.
        let c = try FB.apply("sonique.truncateSilence", [signal], ["threshold": -40, "minimum": 0.5, "action": 1, "compress": 50])
        #expect(abs(c[0].count - Int(3.75 * 48_000)) <= 2, "\(c[0].count)")
        // Short gaps are left alone.
        let short = tone + [Float](repeating: 0, count: 9_600) + tone
        #expect(try FB.apply("sonique.truncateSilence", [short], ["threshold": -40, "minimum": 0.5])[0].count == short.count)
    }

    @Test func stereoWidenerWidthMath() throws {
        let l = FB.sine(1_000, seconds: 0.2), r = FB.sine(1_500, seconds: 0.2)
        let mono = try FB.apply("sonique.stereoWidener", [l, r], ["width": 0, "bassMono": 0])
        #expect(zip(mono[0], mono[1]).allSatisfy { abs($0 - $1) < 1e-6 })
        let same = try FB.apply("sonique.stereoWidener", [l, r], ["width": 100, "bassMono": 0])
        #expect(zip(same[0], l).allSatisfy { abs($0 - $1) < 1e-5 })
    }

    @Test func gainStagingReportsAndApplies() throws {
        let s = FB.sine(1_000, seconds: 5, amplitude: Float(Decibels.toLinear(-30.0)))
        let p = try FB.processor("sonique.gainStaging", ["reference": 2, "target": -6, "ceiling": -1])
        let y = try Signal.run(p, [s, s])
        let peak = Double(Decibels.fromLinear(y[0].map(abs).max() ?? 0))
        #expect(abs(peak - -6) < 0.05, "\(peak)")
        let report = try #require(p.report())
        #expect(report.lines.contains { $0.label == "Suggested gain" && $0.value.hasPrefix("+24") })
        #expect(report.lines.contains { $0.label == "Integrated loudness" })
    }
}
