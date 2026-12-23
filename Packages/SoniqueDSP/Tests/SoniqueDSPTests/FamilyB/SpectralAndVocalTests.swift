import Foundation
import Testing
@testable import SoniqueDSP

@Suite struct SpectralToolTests {
    let inside = 1_000.0, outside = 3_000.0

    func twoTones(seconds: Double = 1) -> [Float] {
        let a = FB.sine(inside, seconds: seconds, amplitude: 0.3), b = FB.sine(outside, seconds: seconds, amplitude: 0.3)
        return zip(a, b).map { $0 + $1 }
    }

    @Test func spectralDeleteRemovesOnlyTheSelectedBand() throws {
        let x = twoTones()
        let y = try FB.apply("sonique.spectralDelete", [x], context: EffectContext(spectralRange: 800...1_250))
        #expect(y[0].count == x.count)
        let mid = y[0][12_000..<36_000], ref = x[12_000..<36_000]
        let removed = FB.db(FB.toneLevel(ref, hz: inside)) - FB.db(FB.toneLevel(mid, hz: inside))
        let kept = FB.db(FB.toneLevel(ref, hz: outside)) - FB.db(FB.toneLevel(mid, hz: outside))
        #expect(removed > 30, "removed \(removed) dB")
        #expect(abs(kept) < 0.5, "outside changed by \(kept) dB")
        #expect(try FB.descriptor("sonique.spectralDelete").requiresSpectralSelection)
    }

    @Test func spectralMaskAttenuatesOnlyItsRegion() throws {
        let x = twoTones(seconds: 2)
        let region = SpectralRegion(startFrame: 48_000, endFrame: 96_000, lowHz: 700, highHz: 1_400, gainDB: -40, feather: 0.1)
        let y = try Signal.run(SpectralMaskProcessor(regions: [region]), [x, x])
        #expect(y[0].count == x.count)
        // Inside the region's core: the 1 kHz tone is attenuated, 3 kHz untouched.
        let core = 62_000..<82_000
        let drop = FB.db(FB.toneLevel(x[core], hz: inside)) - FB.db(FB.toneLevel(y[1][core], hz: inside))
        #expect(drop > 30, "drop \(drop)")
        #expect(abs(FB.db(FB.toneLevel(y[1][core], hz: outside)) - FB.db(FB.toneLevel(x[core], hz: outside))) < 0.5)
        // Before the region nothing changes.
        let before = 8_000..<40_000
        #expect(abs(FB.db(FB.toneLevel(y[0][before], hz: inside)) - FB.db(FB.toneLevel(x[before], hz: inside))) < 0.1)
        // Serialisation round-trip.
        let data = try JSONEncoder().encode(region)
        #expect(try JSONDecoder().decode(SpectralRegion.self, from: data) == region)
    }

    @Test func multiToolSemantics() throws {
        let x = twoTones()
        let mid = 12_000..<36_000
        // Both bounds: notch at the geometric centre.
        let notch = try FB.apply("sonique.spectralEditMulti", [x], context: EffectContext(spectralRange: 900...1_111))
        #expect(FB.db(FB.toneLevel(notch[0][mid], hz: inside)) < FB.db(0.3) - 20)
        #expect(abs(FB.db(FB.toneLevel(notch[0][mid], hz: outside)) - FB.db(0.3)) < 1)
        // Only a low bound (upper edge at Nyquist): low-pass at it removes the band above.
        let lp = try FB.apply("sonique.spectralEditMulti", [x], context: EffectContext(spectralRange: 1_500...24_000))
        #expect(FB.db(FB.toneLevel(lp[0][mid], hz: outside)) < FB.db(0.3) - 6)
        #expect(abs(FB.db(FB.toneLevel(lp[0][mid], hz: inside)) - FB.db(0.3)) < 1.5)
    }

    @Test func parametricEQAndShelvesApplyGain() throws {
        let x = twoTones()
        let mid = 12_000..<36_000
        let eq = try FB.apply("sonique.spectralEditParametricEQ", [x], ["gain": -12], context: EffectContext(spectralRange: 800...1_250))
        #expect(abs(FB.db(FB.toneLevel(eq[0][mid], hz: inside)) - (FB.db(0.3) - 12)) < 0.6)
        let band = try FB.apply("sonique.spectralEditShelves", [x], ["gain": 6], context: EffectContext(spectralRange: 500...2_000))
        #expect(FB.db(FB.toneLevel(band[0][mid], hz: inside)) - FB.db(0.3) > 3)
        #expect(abs(FB.db(FB.toneLevel(band[0][mid], hz: outside)) - FB.db(0.3)) < 3)
    }
}

@Suite struct VocalEffectTests {
    @Test func vocalReductionRemovesCentreKeepsSides() throws {
        let centre = FB.sine(440, seconds: 1, amplitude: 0.3)
        let side = FB.sine(1_500, seconds: 1, amplitude: 0.3)
        let l = zip(centre, side).map { $0 + $1 }
        let r = centre
        let y = try FB.apply("sonique.vocalReductionIsolation", [l, r], ["action": 1])
        let mid = 12_000..<36_000
        for c in 0..<2 {
            let removed = FB.db(0.3) - FB.db(FB.toneLevel(y[c][mid], hz: 440))
            #expect(removed > 30, "ch\(c): \(removed) dB")
        }
        #expect(abs(FB.db(FB.toneLevel(y[0][mid], hz: 1_500)) - FB.db(0.3)) < 1)
        // Isolate: the centre tone survives, the hard-panned one is gone.
        let iso = try FB.apply("sonique.vocalReductionIsolation", [l, r], ["action": 2])
        #expect(abs(FB.db(FB.toneLevel(iso[0][mid], hz: 440)) - FB.db(0.3)) < 1)
        #expect(FB.db(FB.toneLevel(iso[0][mid], hz: 1_500)) < FB.db(0.3) - 20)
    }

    @Test func vocalReductionAnalyze() throws {
        let a = FB.sine(440, seconds: 0.5)
        let p = try FB.processor("sonique.vocalReductionIsolation", ["action": 8])
        let y = try Signal.run(p, [a, a])
        #expect(y[0] == a)
        let report = try #require(p.report())
        #expect(report.lines.contains { $0.label == "Correlation" && $0.value.hasPrefix("100") })
    }

    @Test func noiseSuppressionImprovesSNR() throws {
        let sr = FB.sr
        let n = Int(4 * sr)
        // Speech-like: 140 Hz harmonic series (1/k rolloff) with syllable envelope and pauses.
        var clean = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / sr
            let syllable = max(0, sin(2 * Double.pi * 3 * t))
            let env = t < 0.5 ? 0 : syllable * syllable
            let f0 = 140 * (1 + 0.03 * sin(2 * Double.pi * 0.7 * t))
            var v = 0.0
            for k in 1...25 { v += sin(2 * Double.pi * f0 * Double(k) * t) / Double(k) }
            clean[i] = Float(0.2 * env * v)
        }
        let noise = FB.noise(count: n, amplitude: 0.05, seed: 11)
        let noisy = zip(clean, noise).map { $0 + $1 }
        func snr(_ y: [Float]) -> Double {
            var s = 0.0, e = 0.0
            for i in Int(sr)..<n {
                s += Double(clean[i]) * Double(clean[i])
                e += Double(y[i] - clean[i]) * Double(y[i] - clean[i])
            }
            return 10 * log10(s / e)
        }
        let y = try FB.apply("sonique.noiseSuppression", [noisy])
        #expect(y[0].count == n)
        let before = snr(noisy), after = snr(y[0])
        #expect(after - before >= 6, "SNR \(before) → \(after)")
    }
}
