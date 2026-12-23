import Foundation
import Testing
@testable import SoniqueDSP

@Suite struct FamilyAVolumeCompressionTests {
    @Test func normalizeHitsPeakAndRemovesDC() throws {
        let l = Signal.sine(440, count: 48_000, amplitude: 0.3).map { $0 + 0.1 }
        let r = Signal.sine(660, count: 48_000, amplitude: 0.2).map { $0 - 0.05 }
        let y = try FA.offline("sonique.normalize", ["peakLevel": -1, "removeDC": 1, "applyVolume": 1], [l, r], chunk: 3000)
        let target = Float(Decibels.toLinear(-1.0))
        #expect(abs(max(FA.maxAbs(y[0]), FA.maxAbs(y[1])) - target) < 1e-6)
        for ch in y {
            let mean = ch.reduce(0.0) { $0 + Double($1) } / Double(ch.count)
            #expect(abs(mean) < 1e-5)
        }
        // Joint normalization keeps the channel balance.
        #expect(FA.maxAbs(y[1]) < FA.maxAbs(y[0]))
        let ind = try FA.offline("sonique.normalize", ["peakLevel": -3, "stereoIndependent": 1], [l, r])
        for ch in ind { #expect(abs(FA.maxAbs(ch) - Float(Decibels.toLinear(-3.0))) < 1e-6) }
    }

    @Test(.enabled(if: FA.isRelease)) func normalizePerformance() throws {
        let n = 48_000 * 60
        let x = FA.noise(n, amplitude: 0.5)
        // Best of three, so a busy parallel test run does not make the budget flaky.
        let elapsed = try (0..<3).map { _ in
            try ContinuousClock().measure { _ = try FA.offline("sonique.normalize", [:], [x, x], chunk: 65_536) }
        }.min() ?? .zero
        #expect(elapsed < .milliseconds(50), "Normalize 60 s stereo took \(elapsed)")
    }

    @Test func amplifyNewPeakAndClippingGuard() throws {
        let x = Signal.sine(440, count: 9600, amplitude: 0.25)
        let y = try FA.offline("sonique.amplify", ["mode": 1, "newPeak": -3], [x])[0]
        #expect(abs(FA.maxAbs(y) - Float(Decibels.toLinear(-3.0))) < 1e-5)
        let clipped = try FA.offline("sonique.amplify", ["mode": 0, "amplification": 20, "allowClipping": 0], [x])[0]
        #expect(FA.maxAbs(clipped) <= 1.0001)
        let allowed = try FA.offline("sonique.amplify", ["mode": 0, "amplification": 20, "allowClipping": 1], [x])[0]
        #expect(abs(FA.maxAbs(allowed) - 2.5) < 1e-3)
    }

    @Test func loudnessNormalizationHitsTarget() throws {
        // A program with level changes: tone, quieter noise, silence, louder tone.
        let n = 48_000 * 12
        var l = [Float](repeating: 0, count: n), r = l
        let tone = Signal.sine(1000, count: n, amplitude: 0.1)
        let tone2 = Signal.sine(300, count: n, amplitude: 0.2)
        let hiss = FA.noise(n, amplitude: 0.05)
        for i in 0..<n {
            switch i / 48_000 {
            case 0..<4: l[i] = tone[i]; r[i] = tone[i] * 0.5
            case 4..<7: l[i] = hiss[i]; r[i] = hiss[n - 1 - i]
            case 7..<8: break
            default: l[i] = tone2[i]; r[i] = tone2[i]
            }
        }
        let y = try FA.offline("sonique.loudnessNormalization", ["lufsLevel": -23], [l, r])
        let m = LoudnessMeter.measure(y, sampleRate: FA.sr)
        #expect(abs(m.integrated - -23) < 0.1, "\(m.integrated)")

        let rms = try FA.offline("sonique.loudnessNormalization", ["normalizeTo": 1, "rmsLevel": -20], [l, r])
        let e = (rms[0] + rms[1]).reduce(0.0) { $0 + Double($1 * $1) } / Double(2 * n)
        #expect(abs(10 * log10(e) - -20) < 0.01)

        // True-peak ceiling lowers the gain when the target would overshoot.
        let loud = try FA.offline("sonique.loudnessNormalization", ["lufsLevel": 0, "limitTruePeak": 1, "truePeakCeiling": -1], [l, r])
        #expect(LoudnessMeter.measure(loud, sampleRate: FA.sr).truePeak <= -0.99)
    }

    @Test func compressorStaticTransferFollowsRatio() throws {
        let p = try FA.params("sonique.compressor", ["threshold": -20, "ratio": 4, "kneeWidth": 0, "makeupGain": 0,
                                                      "attack": 1, "release": 10, "lookahead": 0])
        let gc = CompressorProcessor.gainComputer(p)
        #expect(abs(gc.outputDB(-10) - -17.5) < 1e-9)
        #expect(abs(gc.outputDB(-30) - -30) < 1e-9)
        // Steady DC at −6 dBFS settles at −20 + 14/4 = −16.5 dB.
        let x = [Float](repeating: 0.5, count: 48_000)
        let y = try FA.offline("sonique.compressor", p.values.compactMapValues(\.number), [x, x])
        let settled = Double(y[0][47_000])
        #expect(abs(FA.db(settled) - -16.5) < 0.01)
        // Below threshold the signal is untouched.
        let quiet = [Float](repeating: 0.05, count: 24_000)
        let yq = try FA.offline("sonique.compressor", p.values.compactMapValues(\.number), [quiet])
        #expect(abs(yq[0][20_000] - 0.05) < 1e-6)
        // Soft knee sits between the two lines at the threshold.
        let soft = DynamicsKit.GainComputer(thresholdDB: -20, ratio: 4, kneeDB: 10)
        #expect(soft.outputDB(-20) < -20 && soft.outputDB(-20) > -20 - 5)
    }

    @Test func limiterNeverExceedsCeiling() throws {
        let n = 48_000
        var x = FA.gaussian(n, sigma: 0.3)
        for k in stride(from: 1000, to: n, by: 3777) { x[k] = 1.8; x[k + 1] = -1.5 }
        for truePeak in [0.0, 1.0] {
            for knee in [0.0, 1.0] {
                let y = try FA.offline("sonique.limiter", ["threshold": -6, "makeupTarget": -1, "knee": knee, "lookahead": 2,
                                                            "release": 30, "truePeak": truePeak], [x, x.reversed()])
                let ceiling = Float(Decibels.toLinear(-1.0))
                #expect(FA.maxAbs(y[0]) <= ceiling + 1e-6)
                #expect(FA.maxAbs(y[1]) <= ceiling + 1e-6)
                if truePeak == 1 {
                    #expect(LoudnessMeter.measure(y, sampleRate: FA.sr).truePeak < -0.5)
                }
            }
        }
        // Quiet material only gets the make-up gain.
        let q = Signal.sine(100, count: 9600, amplitude: 0.1)
        let yq = try FA.offline("sonique.limiter", ["threshold": -6, "makeupTarget": -1, "knee": 0, "lookahead": 1], [q])[0]
        #expect(abs(FA.maxAbs(yq) - 0.1 * Float(Decibels.toLinear(5.0))) < 1e-3)
    }

    @Test func autoDuckLowersAudioWhenControlIsLoud() throws {
        struct Control: SidechainReader {
            let signal: [Float]
            func read(frame: Int64, into buffer: UnsafeMutableBufferPointer<Float>) {
                for i in 0..<buffer.count {
                    let k = Int(frame) + i
                    buffer[i] = k >= 0 && k < signal.count ? signal[k] : 0
                }
            }
        }
        let n = 48_000 * 6
        let music = [Float](repeating: 0.5, count: n)
        // Voice from 2 s to 4 s.
        let voice = (0..<n).map { i -> Float in i >= 96_000 && i < 192_000 ? 0.3 * Float(sin(Double(i) * 0.05)) : 0 }
        let ctx = EffectContext(sidechain: Control(signal: voice))
        let y = try FA.offline("sonique.autoDuck", ["duckAmount": -12, "outerFadeDown": 0.5, "outerFadeUp": 0.5,
                                                     "innerFadeDown": 0, "innerFadeUp": 0, "maximumPause": 1, "threshold": -30],
                               [music], context: ctx)[0]
        #expect(abs(y[24_000] - 0.5) < 1e-6)                                    // before: untouched
        #expect(abs(FA.db(Double(y[144_000]) / 0.5) - -12) < 0.01)               // during: −12 dB
        #expect(y[80_000] < 0.5 && y[80_000] > Float(0.5 * Decibels.toLinear(-12.0)))  // fading down
        #expect(abs(y[n - 1000] - 0.5) < 1e-6)                                  // after pause + fade: restored
        #expect(throws: DynamicsKit.EffectError.missingSidechain) {
            _ = try FA.offline("sonique.autoDuck", [:], [music])
        }
    }

    @Test func legacyCompressorReducesRangeAndNormalizes() throws {
        let n = 48_000 * 4
        let x = (0..<n).map { i -> Float in (i / 48_000) % 2 == 0 ? 0.9 * Float(sin(Double(i) * 0.03)) : 0.1 * Float(sin(Double(i) * 0.03)) }
        let y = try FA.offline("sonique.legacyCompressor", ["threshold": -30, "ratio": 4, "normalize": 1], [x])[0]
        #expect(abs(FA.maxAbs(y) - 1) < 1e-5)
        // Second 1 is quiet, second 2 loud.
        let quietIn = FA.rms(x[60_000..<90_000]), loudIn = FA.rms(x[108_000..<138_000])
        let quietOut = FA.rms(y[60_000..<90_000]), loudOut = FA.rms(y[108_000..<138_000])
        #expect(FA.db(loudOut / quietOut) < FA.db(loudIn / quietIn) - 6)
        // Same result whatever the host chunk size.
        let y2 = try FA.offline("sonique.legacyCompressor", ["threshold": -30, "ratio": 4, "normalize": 1], [x], chunk: 100_000)[0]
        #expect(y2.count == y.count)
        #expect(zip(y, y2).allSatisfy { abs($0 - $1) < 1e-6 })
    }

    @Test func legacyLimiterStaysUnderLimit() throws {
        let x = FA.gaussian(48_000, sigma: 0.5)
        for type in 0...3 {
            let y = try FA.offline("sonique.legacyLimiter", ["type": Double(type), "limit": -6, "hold": 10, "gainLeft": 3], [x])[0]
            #expect(FA.maxAbs(y) <= Float(Decibels.toLinear(-6.0)) + 1e-5, "type \(type)")
            let m = try FA.offline("sonique.legacyLimiter", ["type": Double(type), "limit": -6, "hold": 10, "makeup": 1], [x])[0]
            #expect(FA.maxAbs(m) <= 1 + 1e-5 && FA.maxAbs(m) > 0.9, "makeup type \(type)")
        }
    }
}
