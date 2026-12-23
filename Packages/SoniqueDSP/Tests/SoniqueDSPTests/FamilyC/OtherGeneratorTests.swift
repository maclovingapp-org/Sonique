import Foundation
import Testing
@testable import SoniqueDSP

@Suite struct OtherGeneratorTests {
    let sr = 48_000.0

    @Test func whiteNoiseIsFlatAndBounded() throws {
        let x = try FamilyC.generate("sonique.noise", ["type": .number(0), "amplitude": .number(0.5)], frames: 240_000)[0]
        #expect(x.count == 240_000)
        #expect(FamilyC.peak(x[...]) <= 0.5)
        let size = 4096
        let s = FamilyC.averagedPower(x, size: size)
        let bands = [(1000.0, 3000.0), (5000, 7000), (10_000, 12_000), (15_000, 17_000), (20_000, 22_000)].map {
            10 * log10(FamilyC.bandPower(s, lo: $0.0, hi: $0.1, size: size, sampleRate: sr))
        }
        let mean = bands.reduce(0, +) / Double(bands.count)
        for b in bands { #expect(abs(b - mean) < 0.75, "\(bands)") }
    }

    @Test func pinkNoiseFallsThreeDBPerOctave() throws {
        let x = try FamilyC.generate("sonique.noise", ["type": .number(1), "amplitude": .number(0.8)], frames: 480_000)[0]
        #expect(FamilyC.peak(x[...]) <= 0.8)
        let size = 8192
        let s = FamilyC.averagedPower(x, size: size)
        let centres = [250.0, 500, 1000, 2000, 4000, 8000]
        let levels = centres.map { 10 * log10(FamilyC.bandPower(s, lo: $0 / 1.19, hi: $0 * 1.19, size: size, sampleRate: sr)) }
        for i in 1..<levels.count {
            let slope = levels[i] - levels[i - 1]
            #expect(abs(slope + 3.01) < 0.8, "octave slope \(slope) dB, levels \(levels)")
        }
    }

    @Test func brownianNoiseIsBoundedAndLowFrequencyHeavy() throws {
        let x = try FamilyC.generate("sonique.noise", ["type": .number(2), "amplitude": .number(0.8)], frames: 96_000)[0]
        #expect(FamilyC.peak(x[...]) <= 0.8)
        let s = FamilyC.averagedPower(x, size: 4096)
        let low = FamilyC.bandPower(s, lo: 100, hi: 200, size: 4096, sampleRate: sr)
        let high = FamilyC.bandPower(s, lo: 3200, hi: 6400, size: 4096, sampleRate: sr)
        #expect(10 * log10(low / high) > 20)
    }

    @Test func noiseIsDeterministicAndDecorrelatedPerChannel() throws {
        let a = try FamilyC.generate("sonique.noise", [:], frames: 10_000, channels: 2)
        let b = try FamilyC.generate("sonique.noise", [:], frames: 10_000, channels: 2, chunk: 333)
        #expect(a == b)
        let r = MeasureKit.StereoAnalysis.measure(left: a[0], right: a[1]).correlation
        #expect(abs(r) < 0.05)
    }

    @Test func silenceIsZero() throws {
        let x = try FamilyC.generate("sonique.silence", [:], frames: 12_345, channels: 2)
        #expect(x[0].count == 12_345 && x[1].count == 12_345)
        #expect(x[0].allSatisfy { $0 == 0 } && x[1].allSatisfy { $0 == 0 })
    }

    @Test func rhythmTrackOnsetsIncludingSwing() throws {
        let values: [String: ParamValue] = ["tempo": .number(120), "beatsPerBar": .number(4), "bars": .number(2), "swing": .number(50), "offset": .number(0.25)]
        let frames = try #require(try FamilyC.intrinsicFrames("sonique.rhythmTrack", values))
        #expect(frames == Int((0.25 + 8 * 0.5) * sr))
        let x = try FamilyC.generate("sonique.rhythmTrack", values, frames: frames, channels: 2, chunk: 1111)
        #expect(x[0].count == frames && x[0] == x[1])
        #expect(FamilyC.peak(x[0][...]) <= 0.8 + 1e-5)
        for k in 0..<8 {
            var t = 0.25 + Double(k) * 0.5
            if k % 2 == 1 { t += 0.5 * 0.5 / 3 }
            let onset = Int((t * sr).rounded())
            #expect(FamilyC.peak(x[0][(onset - 200)..<onset]) == 0, "beat \(k) starts early")
            #expect(FamilyC.peak(x[0][onset..<(onset + 3)]) > 0.05, "beat \(k) missing at \(onset)")
        }
        #expect(FamilyC.peak(x[0][0..<Int(0.25 * sr)]) == 0)
    }

    @Test(arguments: Array(0..<8))
    func everyBeatSoundIsSynthesized(sound: Int) throws {
        let values: [String: ParamValue] = ["sound": .number(Double(sound)), "bars": .number(1), "tempo": .number(60)]
        let frames = try #require(try FamilyC.intrinsicFrames("sonique.rhythmTrack", values))
        let x = try FamilyC.generate("sonique.rhythmTrack", values, frames: frames)[0]
        #expect(x.count == 4 * 48_000)
        let peak = FamilyC.peak(x[...])
        #expect(peak > 0.7 && peak <= 0.8 + 1e-5)
        for k in 0..<4 { #expect(FamilyC.peak(x[(k * 48_000)..<(k * 48_000 + 480)]) > 0.01) }
    }

    @Test func pluckPitchViaYIN() throws {
        for (midi, hz) in [(69, 440.0), (60, 261.6256), (45, 110.0)] {
            let values: [String: ParamValue] = ["pitch": .number(Double(midi)), "duration": .number(1)]
            let frames = try #require(try FamilyC.intrinsicFrames("sonique.pluck", values))
            let x = try FamilyC.generate("sonique.pluck", values, frames: frames)[0]
            #expect(x.count == 48_000)
            #expect(abs(FamilyC.peak(x[...]) - 0.8) < 1e-5)
            let est = try #require(PitchDetector.detect(Array(x[4800..<14_400]), sampleRate: sr))
            let cents = 1200 * log2(est.frequency / hz)
            #expect(abs(cents) < 10, "MIDI \(midi): \(est.frequency) Hz")
        }
    }

    @Test func pluckGradualFadeDecaysFurther() throws {
        let abrupt = try FamilyC.generate("sonique.pluck", ["fade": .number(0)], frames: 48_000)[0]
        let gradual = try FamilyC.generate("sonique.pluck", ["fade": .number(1)], frames: 48_000)[0]
        let tailA = VectorOps.rms(Array(abrupt[43_200...]), 4800), tailG = VectorOps.rms(Array(gradual[43_200...]), 4800)
        #expect(tailG < tailA / 10)
    }

    @Test func rissetDrumAmplitudeDecayAndFundamental() throws {
        let values: [String: ParamValue] = ["frequency": .number(100), "decay": .number(1), "amplitude": .number(0.7)]
        let frames = try #require(try FamilyC.intrinsicFrames("sonique.rissetDrum", values))
        #expect(frames == 48_000)
        let x = try FamilyC.generate("sonique.rissetDrum", values, frames: frames)[0]
        #expect(abs(FamilyC.peak(x[...]) - 0.7) < 1e-5)
        let head = VectorOps.rms(Array(x[0..<4800]), 4800), tail = VectorOps.rms(Array(x[43_200...]), 4800)
        #expect(20 * log10(head / tail) > 40)
        let seg = x[0..<9600]
        #expect(FamilyC.goertzel(seg, frequency: 100, sampleRate: sr) > 20 * FamilyC.goertzel(seg, frequency: 130, sampleRate: sr))
    }

    @Test func impulsePositions() throws {
        let train: [String: ParamValue] = ["mode": .number(1), "interval": .number(0.1), "count": .number(5), "amplitude": .number(0.9)]
        let frames = try #require(try FamilyC.intrinsicFrames("sonique.impulse", train))
        #expect(frames == 24_000)
        let x = try FamilyC.generate("sonique.impulse", train, frames: frames, chunk: 1000)[0]
        let positions = x.indices.filter { x[$0] != 0 }
        #expect(positions == [0, 4800, 9600, 14_400, 19_200])
        #expect(positions.allSatisfy { x[$0] == 0.9 })
        let single = try FamilyC.generate("sonique.impulse", [:], frames: 5000)[0]
        #expect(single.indices.filter { single[$0] != 0 } == [0])
        #expect(try FamilyC.intrinsicFrames("sonique.impulse") == nil)
    }

    @Test func metronomeFollowsProjectTempoWithAccent() throws {
        let context = EffectContext(tempo: 100)
        #expect(try FamilyC.intrinsicFrames("sonique.metronomeTrack") == nil)
        let x = try FamilyC.generate("sonique.metronomeTrack", ["sound": .number(1)], frames: Int(4.8 * sr), context: context)[0]
        #expect(x.count == 230_400)
        let beat = 0.6 * sr
        var peaks = [Float]()
        for k in 0..<8 {
            let onset = Int((Double(k) * beat).rounded())
            if onset > 0 { #expect(FamilyC.peak(x[(onset - 100)..<onset]) == 0) }
            peaks.append(FamilyC.peak(x[onset..<(onset + 2400)]))
        }
        #expect(peaks[0] > peaks[1] * 1.2 && peaks[4] > peaks[5] * 1.2)
        // Fixed tempo mode: bars × beats at the given tempo.
        let fixed = try FamilyC.intrinsicFrames("sonique.metronomeTrack", ["useProjectTempo": .number(0), "tempo": .number(60), "bars": .number(2)])
        #expect(fixed == 8 * 48_000)
    }

    @Test func sampleDataImport() throws {
        let values: [String: ParamValue] = ["data": .text("0.5, -0.25\n1;0")]
        #expect(try FamilyC.intrinsicFrames("sonique.sampleDataImport", values) == 4)
        let x = try FamilyC.generate("sonique.sampleDataImport", values, frames: 4, channels: 2)
        #expect(x[0] == [0.5, -0.25, 1, 0] && x[1] == x[0])
        #expect(throws: MeasureKit.GenerationError.self) {
            _ = try FamilyC.generate("sonique.sampleDataImport", ["data": .text("0.1 abc")], frames: 2)
        }
        let lenient = try FamilyC.generate("sonique.sampleDataImport", ["data": .text("0.1 abc"), "invalid": .number(1)], frames: 3)[0]
        #expect(lenient == [0.1, 0, 0])
    }
}
