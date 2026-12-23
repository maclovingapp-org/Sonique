import Foundation
import Testing
@testable import SoniqueDSP

@Suite struct DelayReverbTests {
    @Test func echoImpulseResponse() throws {
        var x = [Float](repeating: 0, count: 48_000)
        x[0] = 1
        let y = try FB.apply("sonique.echo", [x], ["delay": 0.1, "decay": 0.5])
        #expect(y[0].count == x.count)
        let d = 4_800
        for n in 0..<10 {
            let expected = pow(0.5, Double(n))
            #expect(abs(Double(y[0][n * d]) - expected) < 1e-6, "tap \(n)")
            if n > 0 { #expect(abs(y[0][n * d - 1]) < 1e-9 && abs(y[0][n * d + 1]) < 1e-9) }
        }
    }

    @Test func delayRegularEchoTimesAndLevels() throws {
        var x = [Float](repeating: 0, count: 4_800)
        x[0] = 1
        let y = try FB.apply("sonique.delay", [x], ["delayTime": 0.1, "delayLevel": -6, "echoes": 3])
        // Duration grows by 3 × 0.1 s.
        #expect(y[0].count == 4_800 + 3 * 4_800)
        for n in 1...3 {
            let expected = Decibels.toLinear(-6.0 * Double(n))
            #expect(abs(Double(y[0][n * 4_800]) - expected) < 1e-4, "echo \(n): \(y[0][n * 4_800])")
        }
        let fixed = try FB.apply("sonique.delay", [x], ["delayTime": 0.1, "echoes": 3, "allowDurationChange": 0])
        #expect(fixed[0].count == x.count)
    }

    @Test func bouncingBallGapsShrink() {
        var p = EffectParameters()
        p.set("delayType", 1)
        p.set("delayTime", 1)
        p.set("echoes", 4)
        let t = Delay(p).echoTimes()
        // Gaps 4, 3, 2, 1 × (1/4) s.
        #expect(t.map { ($0 * 100).rounded() / 100 } == [1, 1.75, 2.25, 2.5])
        p.set("delayType", 2)
        #expect(Delay(p).echoTimes().map { ($0 * 100).rounded() / 100 } == [0.25, 0.75, 1.5, 2.5])
    }

    @Test func reverbTailDecays() throws {
        var x = [Float](repeating: 0, count: 48_000 * 3)
        for i in 0..<480 { x[i] = Float(sin(Double(i) * 0.3)) * 0.5 }
        let y = try FB.apply("sonique.reverb", [x, x])
        let early = FB.rms(y[0][12_000..<24_000])
        let late = FB.rms(y[0][96_000..<108_000])
        #expect(early > 1e-3, "tail present: \(early)")
        #expect(late < early * 0.5, "tail decays: \(early) → \(late)")
        let d = try FB.descriptor("sonique.reverb")
        let rt = try #require(d.makeRealtime?(d.defaultParameters))
        rt.prepare(sampleRate: FB.sr, maximumFrames: 512, channelCount: 2)
        #expect(rt.tailFrames > 48_000 / 2)
    }

    @Test func reverbWetOnlyHasNoDirectSignal() throws {
        var x = [Float](repeating: 0, count: 48_000)
        x[100] = 1
        let wet = try FB.apply("sonique.reverb", [x], ["wetOnly": 1, "preDelay": 20])
        // With 20 ms pre-delay and wet only, nothing arrives before the pre-delay.
        #expect(wet[0][0..<(100 + 959)].allSatisfy { abs($0) < 1e-9 })
        #expect(FB.rms(wet[0][2_000..<20_000]) > 1e-4)
        let dry = try FB.apply("sonique.reverb", [x], ["wetOnly": 0, "dryGain": 0])
        #expect(abs(dry[0][100] - 1) < 1e-6)
    }
}
