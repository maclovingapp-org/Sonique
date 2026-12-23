import Foundation
import Testing
@testable import SoniqueDSP

@Suite struct FamilyAFadingTests {
    @Test func fadeInAndOutEndpoints() throws {
        let x = [Float](repeating: 0.8, count: 10_001)
        let fin = try FA.offline("sonique.fadeIn", [:], [x, x], chunk: 777)
        #expect(fin[0].first == 0)
        #expect(abs((fin[0].last ?? 0) - 0.8) < 1e-6)
        #expect(abs(fin[1][5000] - 0.4) < 1e-6)
        let fout = try FA.offline("sonique.fadeOut", [:], [x], chunk: 4096)[0]
        #expect(abs(fout[0] - 0.8) < 1e-6)
        #expect(fout.last == 0)
        for i in stride(from: 0, to: x.count, by: 997) { #expect(abs(fin[0][i] - fout[x.count - 1 - i]) < 1e-6) }
    }

    @Test func adjustableFadePresetsHitEndpoints() throws {
        for preset in 1...12 {
            let p = try FA.params("sonique.adjustableFade", ["preset": Double(preset)])
            let fadesIn = preset % 2 == 1
            let g0 = AdjustableFadeProcessor.gain(p, at: 0), g1 = AdjustableFadeProcessor.gain(p, at: 1)
            #expect(abs(g0 - (fadesIn ? 0 : 1)) < 1e-9, "preset \(preset) start")
            #expect(abs(g1 - (fadesIn ? 1 : 0)) < 1e-9, "preset \(preset) end")
        }
        // Custom: fade down from 100 % to 25 %, mid-fade adjust makes the middle louder.
        let base = try FA.params("sonique.adjustableFade", ["type": 1, "gain0": 25, "gain1": 100, "curve": 0])
        let rounder = try FA.params("sonique.adjustableFade", ["type": 1, "gain0": 25, "gain1": 100, "curve": 50])
        #expect(abs(AdjustableFadeProcessor.gain(base, at: 0) - 1) < 1e-9)
        #expect(abs(AdjustableFadeProcessor.gain(base, at: 1) - 0.25) < 1e-9)
        #expect(AdjustableFadeProcessor.gain(rounder, at: 0.5) > AdjustableFadeProcessor.gain(base, at: 0.5))
        // dB units: −12 dB to 0 dB, S-curve up.
        let db = try FA.params("sonique.adjustableFade", ["type": 2, "units": 1, "gain0": -12, "gain1": 0])
        #expect(abs(AdjustableFadeProcessor.gain(db, at: 0) - Decibels.toLinear(-12.0)) < 1e-9)
        #expect(abs(AdjustableFadeProcessor.gain(db, at: 1) - 1) < 1e-9)
        let y = try FA.offline("sonique.adjustableFade", ["preset": 11], [[Float](repeating: 1, count: 4801)])[0]
        #expect(y[0] == 0 && abs(y[2400] - 0.5) < 1e-3 && abs(y[4800] - 1) < 1e-6)
    }

    @Test func crossfadeCurvesAreComplementary() {
        for u in stride(from: 0.0, through: 1.0, by: 0.05) {
            let gIn = DynamicsKit.CrossfadeCurve.constantGain.gain(fadeIn: true, position: u)
            let gOut = DynamicsKit.CrossfadeCurve.constantGain.gain(fadeIn: false, position: u)
            #expect(abs(gIn + gOut - 1) < 1e-12)
            let pIn = DynamicsKit.CrossfadeCurve.constantPower.gain(fadeIn: true, position: u)
            let pOut = DynamicsKit.CrossfadeCurve.constantPower.gain(fadeIn: false, position: u)
            #expect(abs(pIn * pIn + pOut * pOut - 1) < 1e-12)
            let sIn = DynamicsKit.CrossfadeCurve.sCurve.gain(fadeIn: true, position: u)
            let sOut = DynamicsKit.CrossfadeCurve.sCurve.gain(fadeIn: false, position: u)
            #expect(abs(sIn + sOut - 1) < 1e-12)
        }
        #expect(DynamicsKit.CrossfadeCurve.allCases.allSatisfy { $0.gain(fadeIn: true, position: 0) == 0 && abs($0.gain(fadeIn: true, position: 1) - 1) < 1e-12 })
    }

    @Test func crossfadeTracksAutomaticDirection() throws {
        let n = 9601
        let decaying = (0..<n).map { i in Float(1 - Double(i) / Double(n)) }
        let rising = Array(decaying.reversed())
        let out = try FA.offline("sonique.crossfadeTracks", ["type": 1, "direction": 0], [decaying])[0]
        #expect(abs(out[0] - decaying[0]) < 1e-6 && out[n - 1] == 0)     // louder start ⇒ fade out
        let inn = try FA.offline("sonique.crossfadeTracks", ["type": 1, "direction": 0], [rising])[0]
        #expect(inn[0] == 0 && abs(inn[n - 1] - rising[n - 1]) < 1e-6)   // louder end ⇒ fade in
        let forced = try FA.offline("sonique.crossfadeTracks", ["type": 2, "direction": 1], [decaying])[0]
        #expect(forced[0] == 0)
    }

    @Test func studioFadeOutEndsSilentAndStartsUnchanged() throws {
        let x = Signal.sine(3000, count: 48_000, amplitude: 0.5)
        let y = try FA.offline("sonique.studioFadeOut", [:], [x], chunk: 1000)[0]
        #expect(y.count == x.count)
        #expect(abs(y[0] - x[0]) < 1e-6 && abs(y[5] - x[5]) < 1e-3)
        #expect(abs(y[x.count - 1]) < 1e-6)
        // The tail is darker than a plain gain curve: 3 kHz is filtered as well as faded.
        let u = 0.7
        let i = Int(u * Double(x.count - 1))
        let plain = FA.rms(x[(i - 480)..<(i + 480)]) * StudioFadeOutProcessor.gain(at: u)
        #expect(FA.rms(y[(i - 480)..<(i + 480)]) < plain * 0.8)
    }
}
