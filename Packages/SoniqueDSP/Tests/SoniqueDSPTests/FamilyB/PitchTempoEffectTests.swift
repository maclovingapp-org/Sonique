import Foundation
import Testing
@testable import SoniqueDSP

@Suite struct PitchTempoEffectTests {
    @Test(arguments: [0.0, 1.0])
    func changeTempoLength(highQuality: Double) throws {
        let x = FB.sine(220, seconds: 1)
        for pct in [-50.0, -20, 25, 100] {
            let y = try FB.apply("sonique.changeTempo", [x, x], ["percent": pct, "highQuality": highQuality])
            let expected = Int((Double(x.count) * 100 / (100 + pct)).rounded())
            #expect(y[0].count == expected && y[1].count == expected, "\(pct)%: \(y[0].count) vs \(expected)")
            let mid = y[0].count / 2
            #expect(abs(FB.pitch(y[0][(mid - 4096)..<(mid + 4096)]) / 220 - 1) < 0.01)
        }
    }

    @Test func changeTempoByBPMAndLength() throws {
        let x = FB.sine(300, seconds: 2)
        let bpm = try FB.apply("sonique.changeTempo", [x], ["specify": 1, "fromBPM": 100, "toBPM": 125])
        #expect(bpm[0].count == Int((Double(x.count) * 0.8).rounded()))
        let len = try FB.apply("sonique.changeTempo", [x], ["specify": 2, "toLength": 3])
        #expect(len[0].count == 144_000)
    }

    @Test func changeSpeedAndPitchLengthAndPitch() throws {
        let x = FB.sine(220, seconds: 1)
        let y = try FB.apply("sonique.changeSpeedAndPitch", [x, x], ["percent": 50])
        #expect(y[0].count == 32_000 && y[1].count == 32_000)
        #expect(abs(FB.pitch(y[0][8_000..<24_000]) / 330 - 1) < 0.01)
        // Vinyl 33⅓ → 45 RPM: speed × 1.35.
        let v = try FB.apply("sonique.changeSpeedAndPitch", [x], ["specify": 2, "fromRPM": 0, "toRPM": 1])
        #expect(v[0].count == Int((48_000 / 1.35).rounded()))
        #expect(abs(FB.pitch(v[0][8_000..<24_000]) / (220 * 1.35) - 1) < 0.01)
    }

    @Test func changePitchSemitonesKeepsLength() throws {
        let x = FB.sine(220, seconds: 1)
        for hq in [0.0, 1.0] {
            let y = try FB.apply("sonique.changePitch", [x], ["semitones": 12, "highQuality": hq])
            #expect(y[0].count == x.count)
            #expect(abs(FB.pitch(y[0][16_000..<32_000]) / 440 - 1) < 0.01)
        }
    }

    @Test func changePitchDetectsStartingPitch() throws {
        let x = FB.sine(220, seconds: 1)
        let d = try FB.descriptor("sonique.changePitch")
        var p = d.defaultParameters
        p.set("specify", 3)       // Note
        p.set("toNote", 57 + 3)   // A3 → C4
        let proc = d.makeOffline(p.normalized(for: d.params))
        #expect(proc.needsAnalysisPass)
        let y = try Signal.run(proc, [x])
        #expect(y[0].count == x.count)
        let target = Pitch.frequency(midiNote: 60)
        #expect(abs(FB.pitch(y[0][16_000..<32_000]) / target - 1) < 0.01)
        let report = try #require(proc.report())
        #expect(report.lines.contains { $0.label == "Detected starting pitch" && $0.value.hasPrefix("220") })
    }

    @Test func paulstretchLength() throws {
        let x = FB.sine(440, seconds: 0.5)
        let y = try FB.apply("sonique.paulstretch", [x, x], ["stretchFactor": 4, "timeResolution": 0.1])
        #expect(y[0].count == 96_000 && y[1].count == 96_000)
        // Energy is preserved in the steady part and stays at the source pitch.
        let level = FB.rms(y[0][24_000..<72_000]) / FB.rms(x[4_800..<19_200])
        #expect(level > 0.5 && level < 2, "level \(level)")
        #expect(FB.toneLevel(y[0][24_000..<72_000], hz: 440) > 0.1)
    }

    @Test func slidingStretchLengthFollowsIntegral() throws {
        let x = FB.sine(220, seconds: 2)
        let y = try FB.apply("sonique.slidingStretch", [x], ["tempoStart": 0, "tempoEnd": 100])
        // ∫ 1 / (1 + t) dt over [0, 1] = ln 2.
        let expected = Double(x.count) * log(2)
        #expect(abs(Double(y[0].count) - expected) / expected < 0.01, "\(y[0].count) vs \(expected)")
        let pitched = try FB.apply("sonique.slidingStretch", [x], ["pitchStart": 12, "pitchEnd": 12])
        #expect(pitched[0].count == x.count)
        #expect(abs(FB.pitch(pitched[0][40_000..<56_000]) / 440 - 1) < 0.01)
    }
}
