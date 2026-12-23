import Foundation
import Testing
@testable import SoniqueDSP

@Suite struct FamilyARepairTests {
    /// 6 s: 2 s noise only, 2 s noise + 1 kHz tone, 2 s noise only.
    static func noisyProgram(channels: Int = 1) -> (signal: [[Float]], tone: [Float]) {
        let n = 48_000 * 6
        let tone = Signal.sine(1000, count: n, amplitude: 0.5).enumerated().map { i, v in i >= 96_000 && i < 192_000 ? v : 0 }
        let signal = (0..<channels).map { c -> [Float] in
            let noise = FA.gaussian(n, sigma: 0.02, seed: UInt64(11 + c))
            return (0..<n).map { tone[$0] + noise[$0] }
        }
        return (signal, tone)
    }

    @Test func noiseReductionLowersFloorAndKeepsTone() throws {
        let (x, tone) = Self.noisyProgram()
        let profile = try #require(NoiseProfileBuilder.profile(of: [Array(x[0][0..<96_000])], sampleRate: FA.sr))
        #expect(profile.fftSize == 2048 && profile.meanPower.count == 1025)
        let ctx = EffectContext(noiseProfile: profile)
        let y = try FA.offline("sonique.noiseReduction", ["noiseReduction": 12, "sensitivity": 6, "frequencySmoothing": 3], x, chunk: 5000, context: ctx)[0]
        #expect(y.count == x[0].count)
        // Noise-only tail (not used for the profile).
        let before = FA.rms(x[0][230_000..<280_000]), after = FA.rms(y[230_000..<280_000])
        #expect(FA.db(after / before) <= -10, "noise floor change \(FA.db(after / before)) dB")
        // Tone region: output tone level vs clean tone within 1 dB.
        let toneIn = FA.rms(tone[120_000..<170_000]), toneOut = FA.rms(y[120_000..<170_000])
        #expect(abs(FA.db(toneOut / toneIn)) < 1, "tone change \(FA.db(toneOut / toneIn)) dB")
        // Residue mode returns (roughly) the removed noise, not the tone.
        let residue = try FA.offline("sonique.noiseReduction", ["mode": 1], x, context: ctx)[0]
        #expect(FA.rms(residue[120_000..<170_000]) < toneIn * 0.2)
        #expect(throws: DynamicsKit.EffectError.missingNoiseProfile) {
            _ = try FA.offline("sonique.noiseReduction", [:], x)
        }
    }

    @Test(.enabled(if: FA.isRelease)) func noiseReductionPerformance() throws {
        let n = 48_000 * 60
        let l = FA.gaussian(n, sigma: 0.05, seed: 1), r = FA.gaussian(n, sigma: 0.05, seed: 2)
        let profile = try #require(NoiseProfileBuilder.profile(of: [Array(l[0..<48_000])], sampleRate: FA.sr))
        let elapsed = try (0..<2).map { _ in
            try ContinuousClock().measure {
                _ = try FA.offline("sonique.noiseReduction", [:], [l, r], chunk: 65_536, context: EffectContext(noiseProfile: profile))
            }
        }.min() ?? .zero
        #expect(elapsed < .milliseconds(500), "Noise Reduction 60 s stereo took \(elapsed)")
    }

    @Test func noiseGateAttenuatesBelowThreshold() throws {
        let n = 48_000
        let hiss = FA.noise(n, amplitude: 0.001)               // peaks −60 dBFS
        let y = try FA.offline("sonique.noiseGate", ["threshold": -48, "levelReduction": -24, "attack": 10, "hold": 50, "decay": 100], [hiss])[0]
        let change = FA.db(FA.rms(y[24_000...]) / FA.rms(hiss[24_000...]))
        #expect(abs(change - -24) < 0.1, "\(change)")
        // A loud tone opens the gate fully.
        let tone = Signal.sine(440, count: n, amplitude: 0.5)
        let open = try FA.offline("sonique.noiseGate", ["threshold": -48, "levelReduction": -24], [tone])[0]
        #expect(abs(FA.db(FA.rms(open[24_000...]) / FA.rms(tone[24_000...]))) < 0.01)
        // Frequency-limited gating leaves lows alone.
        let low = Signal.sine(200, count: n, amplitude: 0.001)
        let lowOut = try FA.offline("sonique.noiseGate", ["threshold": -48, "levelReduction": -24, "gateFrequency": 4], [low])[0]
        #expect(abs(FA.db(FA.rms(lowOut[24_000...]) / FA.rms(low[24_000...]))) < 0.5)
        // Analyze mode reports and passes audio through.
        let d = try FA.descriptor("sonique.noiseGate")
        let analyzer = d.makeOffline(try FA.params("sonique.noiseGate", ["mode": 1]))
        let passed = try Signal.run(analyzer, [hiss])[0]
        #expect(passed == hiss)
        #expect(analyzer.report()?.lines.count == 2)
    }

    @Test func clickRemovalRemovesSpike() throws {
        let clean = Signal.sine(440, count: 48_000, amplitude: 0.1)
        var x = clean
        for k in 20_000..<20_003 { x[k] += 0.8 }
        let y = try FA.offline("sonique.clickRemoval", ["threshold": 200, "width": 20], [x])[0]
        var err: Float = 0
        for k in 19_950..<20_050 { err = max(err, abs(y[k] - clean[k])) }
        #expect(err < 0.02, "\(err)")
        // Untouched elsewhere.
        #expect(y[10_000] == x[10_000])
        #expect(throws: DynamicsKit.EffectError.self) { _ = try FA.offline("sonique.clickRemoval", [:], [[Float](repeating: 0, count: 1000)]) }
    }

    @Test func clipFixRestoresClippedSine() throws {
        let n = 200_000
        let clean = Signal.sine(200, count: n, amplitude: 1)
        let clipped = clean.map { min(max($0, -0.7), 0.7) }
        let y = try FA.offline("sonique.clipFix", ["threshold": 95, "gain": 0], [clipped], chunk: 3333)[0]
        let before = FA.rms(zip(clipped, clean).map { $0 - $1 }[1000..<(n - 1000)])
        let after = FA.rms(zip(y, clean).map { $0 - $1 }[1000..<(n - 1000)])
        #expect(after < before * 0.25, "error \(after) vs clipped \(before)")
        // Chunk size independence and the amplitude reduction.
        let y2 = try FA.offline("sonique.clipFix", ["threshold": 95, "gain": -6], [clipped], chunk: 100_000)[0]
        let scale = Float(Decibels.toLinear(-6.0))
        #expect(zip(y, y2).allSatisfy { abs($0 * scale - $1) < 1e-6 })
    }

    @Test func repairFillsGap() throws {
        let ctx = DynamicsKit.RepairRequest.contextFrames
        let gap = 64
        let clean = Signal.sine(440, count: ctx * 2 + gap, amplitude: 0.8)
        var damaged = clean
        for k in ctx..<(ctx + gap) { damaged[k] = k % 2 == 0 ? 1 : -1 }
        let y = try FA.offline("sonique.repair", [:], [damaged])[0]
        var err: Float = 0
        for k in ctx..<(ctx + gap) { err = max(err, abs(y[k] - clean[k])) }
        #expect(err < 1e-2, "\(err)")
        #expect(Array(y[0..<ctx]) == Array(damaged[0..<ctx]))
        // Pure function, including a gap at the very start (solved reversed).
        let front = DynamicsKit.interpolateGap(samples: clean.indices.map { $0 < 32 ? 0 : clean[$0] }, gapStart: 0, gapLength: 32)
        #expect((0..<32).allSatisfy { abs(front[$0] - clean[$0]) < 1e-2 })
        // Request helper and the 128-sample limit.
        let req = DynamicsKit.RepairRequest(damagedStart: 100, damagedLength: 50, trackLength: 10_000)
        #expect(req.contextBefore == 100 && req.contextAfter == ctx && req.readStart == 0 && req.isValid)
        #expect(throws: DynamicsKit.EffectError.selectionTooLong(maximumFrames: 128)) {
            _ = try FA.offline("sonique.repair", [:], [[Float](repeating: 0, count: 2 * ctx + 200)])
        }
    }

    @Test func deHumRemovesMainsHarmonics() throws {
        for f in [60.0, 120, 180] {
            let g = try FA.sineGainDB("sonique.deHum", ["mains": 1, "harmonics": 8, "q": 30], frequency: f, frames: 96_000)
            #expect(g < -40, "\(f) Hz: \(g)")
        }
        let music = try FA.sineGainDB("sonique.deHum", ["mains": 1, "harmonics": 8, "q": 30], frequency: 1000)
        #expect(abs(music) < 0.5)
    }

    @Test func deEsserReducesOnlySibilance() throws {
        let n = 48_000
        let ess = Signal.sine(7000, count: n, amplitude: 0.5)
        let vowel = Signal.sine(300, count: n, amplitude: 0.5)
        let p: [String: Double] = ["threshold": -30, "frequency": 7000, "bandwidth": 1, "ratio": 10, "maxReduction": 12]
        let yEss = try FA.offline("sonique.deEsser", p, [ess])[0]
        let yVowel = try FA.offline("sonique.deEsser", p, [vowel])[0]
        #expect(FA.db(FA.rms(yEss[24_000...]) / FA.rms(ess[24_000...])) < -10)
        #expect(abs(FA.db(FA.rms(yVowel[24_000...]) / FA.rms(vowel[24_000...]))) < 0.5)
    }
}
