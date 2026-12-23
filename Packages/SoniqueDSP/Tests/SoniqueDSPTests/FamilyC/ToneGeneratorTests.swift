import Foundation
import Testing
@testable import SoniqueDSP

@Suite struct ToneGeneratorTests {
    let sr = 48_000.0

    @Test func generatorsAreRegistered() throws {
        let ids = ["tone", "chirp", "dtmfTones", "noise", "silence", "rhythmTrack", "pluck", "rissetDrum", "sweep", "impulse", "metronomeTrack", "sampleDataImport"]
        for id in ids {
            let d = try FamilyC.descriptor("sonique.\(id)")
            #expect(d.kind == .generator)
            #expect(d.category == .generator)
        }
        let all = EffectRegistry.all.map(\.id)
        #expect(Set(all).count == all.count)
    }

    @Test(arguments: [0, 1, 2, 3, 4])
    func toneFrameCountAmplitudeAndFrequency(waveform: Int) throws {
        let frames = 48_123
        let out = try FamilyC.generate("sonique.tone", ["waveform": .number(Double(waveform)), "frequency": .number(440), "amplitude": .number(0.5)],
                                       frames: frames, channels: 2, chunk: 1000)
        #expect(out.count == 2)
        #expect(out[0].count == frames && out[1].count == frames)
        #expect(out[0] == out[1])
        let peak = FamilyC.peak(out[0][...])
        // The additive "no alias" square keeps a small Gibbs overshoot, as in Audacity.
        let limit: Float = waveform == 3 ? 0.5 * 1.1 : 0.5 + 1e-5
        #expect(peak <= limit)
        #expect(peak >= 0.45)
        let f = FamilyC.zeroCrossingFrequency(out[0][...], sampleRate: sr)
        #expect(abs(f - 440) < 0.5, "waveform \(waveform): \(f) Hz")
    }

    @Test func sineMatchesAnalyticSignal() throws {
        let out = try FamilyC.generate("sonique.tone", ["frequency": .number(1000), "amplitude": .number(0.8)], frames: 48_000)
        for i in stride(from: 0, to: 48_000, by: 997) {
            let expected = 0.8 * sin(2 * Double.pi * 1000 * Double(i) / sr)
            #expect(abs(Double(out[0][i]) - expected) < 1e-4)
        }
    }

    /// Energy away from the true odd harmonics (i.e. aliases) relative to the total.
    private func aliasResidualDB(waveform: Int) throws -> Double {
        let f0 = 1234.5
        let x = try FamilyC.generate("sonique.tone", ["waveform": .number(Double(waveform)), "frequency": .number(f0), "amplitude": .number(0.8)], frames: 96_000)[0]
        let size = 16_384
        let power = FamilyC.averagedPower(x, size: size)
        let binHz = sr / Double(size)
        var harmonic = [Bool](repeating: false, count: power.count)
        var k = 1.0
        while k * f0 < sr / 2 {
            let centre = Int((k * f0 / binHz).rounded())
            for b in max(centre - 8, 0)...min(centre + 8, power.count - 1) { harmonic[b] = true }
            k += 2
        }
        var total = 0.0, residual = 0.0
        for b in 1..<power.count {
            total += power[b]
            if !harmonic[b] { residual += power[b] }
        }
        return 10 * log10(residual / total)
    }

    @Test func squareNoAliasHasNegligibleAliasing() throws {
        let naive = try aliasResidualDB(waveform: 1)
        let clean = try aliasResidualDB(waveform: 3)
        #expect(naive > -45, "naive square should alias (\(naive) dB)")
        #expect(clean < -80, "no-alias square residual \(clean) dB")
        #expect(clean < naive - 30)
    }

    @Test func sawtoothIsBandLimitedBetterThanNaive() throws {
        let f0 = 1234.5
        let blep = try FamilyC.generate("sonique.tone", ["waveform": .number(2), "frequency": .number(f0)], frames: 96_000)[0]
        let naive: [Float] = (0..<96_000).map { i in
            let t = (Double(i) * f0 / sr + 0.5).truncatingRemainder(dividingBy: 1)
            return Float(0.8 * (2 * t - 1))
        }
        let blepResidual = aliasResidualDBAllHarmonics(blep, f0: f0)
        let naiveResidual = aliasResidualDBAllHarmonics(naive, f0: f0)
        #expect(blepResidual < naiveResidual - 12, "PolyBLEP \(blepResidual) dB vs naive \(naiveResidual) dB")
    }

    private func aliasResidualDBAllHarmonics(_ x: [Float], f0: Double) -> Double {
        let size = 16_384
        let power = FamilyC.averagedPower(x, size: size)
        let binHz = sr / Double(size)
        var harmonic = [Bool](repeating: false, count: power.count)
        var k = 1.0
        while k * f0 < sr / 2 {
            let centre = Int((k * f0 / binHz).rounded())
            for b in max(centre - 8, 0)...min(centre + 8, power.count - 1) { harmonic[b] = true }
            k += 1
        }
        var total = 0.0, residual = 0.0
        for b in 1..<power.count {
            total += power[b]
            if !harmonic[b] { residual += power[b] }
        }
        return 10 * log10(residual / total)
    }

    @Test func chirpInstantaneousFrequencyAndAmplitude() throws {
        let values: [String: ParamValue] = ["startFrequency": .number(440), "endFrequency": .number(1320), "duration": .number(2)]
        let frames = try #require(try FamilyC.intrinsicFrames("sonique.chirp", values))
        #expect(frames == 96_000)
        let x = try FamilyC.generate("sonique.chirp", values, frames: frames)[0]
        #expect(x.count == frames)
        // Mean frequency over the first/last 0.1 s of a linear glide.
        let first = FamilyC.zeroCrossingFrequency(x[0..<4800], sampleRate: sr)
        let last = FamilyC.zeroCrossingFrequency(x[(frames - 4800)...], sampleRate: sr)
        #expect(abs(first - (440 + 880 * 0.025)) < 5, "\(first)")
        #expect(abs(last - (1320 - 880 * 0.025)) < 5, "\(last)")
        // Amplitude glides 0.8 → 0.1.
        #expect(abs(FamilyC.peak(x[0..<2400]) - 0.8) < 0.02)
        #expect(abs(FamilyC.peak(x[(frames - 2400)...]) - 0.1) < 0.02)
        #expect(FamilyC.peak(x[...]) <= 0.8 + 1e-5)
    }

    @Test func logarithmicChirpIsGeometricAtMidpoint() throws {
        let values: [String: ParamValue] = ["startFrequency": .number(200), "endFrequency": .number(3200), "interpolation": .number(1),
                                            "duration": .number(2), "startAmplitude": .number(0.5), "endAmplitude": .number(0.5)]
        let x = try FamilyC.generate("sonique.chirp", values, frames: 96_000)[0]
        let mid = FamilyC.zeroCrossingFrequency(x[(48_000 - 1200)..<(48_000 + 1200)], sampleRate: sr)
        #expect(abs(mid - 800) / 800 < 0.02, "\(mid)")
    }

    @Test func sweepLinearVersusLogarithmicMidpoint() throws {
        for (type, expected) in [(0, 5050.0), (1, 1000.0)] {
            let values: [String: ParamValue] = ["type": .number(Double(type)), "startFrequency": .number(100), "endFrequency": .number(10_000), "duration": .number(4)]
            let frames = try #require(try FamilyC.intrinsicFrames("sonique.sweep", values))
            #expect(frames == 192_000)
            let x = try FamilyC.generate("sonique.sweep", values, frames: frames, channels: 2)
            #expect(x[0].count == frames && x[0] == x[1])
            #expect(FamilyC.peak(x[0][...]) <= 0.5 + 1e-5)
            let mid = FamilyC.zeroCrossingFrequency(x[0][(96_000 - 1200)..<(96_000 + 1200)], sampleRate: sr)
            #expect(abs(mid - expected) / expected < 0.02, "type \(type): \(mid)")
            // Fades: silent at both ends.
            #expect(abs(x[0][0]) < 1e-6)
            #expect(abs(x[0][frames - 1]) < 1e-6)
        }
    }

    @Test func dtmfSymbolMapping() {
        #expect(MeasureKit.DTMF.frequencies(for: "5")?.low == 770)
        #expect(MeasureKit.DTMF.frequencies(for: "a")?.high == 1336)
        #expect(MeasureKit.DTMF.frequencies(for: "D")?.high == 1633)
        #expect(MeasureKit.DTMF.frequencies(for: "?") == nil)
        #expect(MeasureKit.DTMF.symbols(in: "a-b 1") == ["a", "b", "1"])
        let t = MeasureKit.DTMF.timing(toneCount: 8, duration: 1, dutyCycle: 55)
        #expect(abs(8 * t.tone + 7 * t.silence - 1) < 1e-12)
        #expect(abs(t.tone / (t.tone + t.silence) - 0.55) < 1e-12)
    }

    @Test func dtmfEveryDigitHasItsTwoFrequencies() throws {
        let sequence = "0123456789ABCD*#"
        let values: [String: ParamValue] = ["sequence": .text(sequence), "duration": .number(4), "dutyCycle": .number(50)]
        let frames = try #require(try FamilyC.intrinsicFrames("sonique.dtmfTones", values))
        let x = try FamilyC.generate("sonique.dtmfTones", values, frames: frames)[0]
        #expect(x.count == frames)
        #expect(FamilyC.peak(x[...]) <= 0.8 + 1e-5)
        let t = MeasureKit.DTMF.timing(toneCount: sequence.count, duration: 4, dutyCycle: 50)
        let all = [697.0, 770, 852, 941, 1209, 1336, 1477, 1633]
        for (i, symbol) in sequence.enumerated() {
            let f = try #require(MeasureKit.DTMF.frequencies(for: symbol))
            let start = Int((Double(i) * (t.tone + t.silence) + 0.1 * t.tone) * sr)
            let end = Int((Double(i) * (t.tone + t.silence) + 0.9 * t.tone) * sr)
            let seg = x[start..<end]
            let pLow = FamilyC.goertzel(seg, frequency: f.low, sampleRate: sr)
            let pHigh = FamilyC.goertzel(seg, frequency: f.high, sampleRate: sr)
            for other in all where other != f.low && other != f.high {
                let p = FamilyC.goertzel(seg, frequency: other, sampleRate: sr)
                #expect(pLow > 50 * p && pHigh > 50 * p, "symbol \(symbol) at \(other) Hz")
            }
            // Silence between tones.
            let gapStart = Int((Double(i) * (t.tone + t.silence) + t.tone + 0.2 * t.silence) * sr)
            if i < sequence.count - 1 { #expect(FamilyC.peak(x[gapStart..<(gapStart + 100)]) == 0) }
        }
    }
}
