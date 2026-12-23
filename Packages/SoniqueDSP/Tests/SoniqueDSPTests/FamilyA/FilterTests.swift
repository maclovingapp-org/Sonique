import Foundation
import Testing
@testable import SoniqueDSP

@Suite struct FamilyAFilterTests {
    @Test func notchKillsToneAndPassesOthers() throws {
        let hit = try FA.sineGainDB("sonique.notchFilter", ["frequency": 1000, "q": 1], frequency: 1000)
        #expect(hit < -40, "\(hit)")
        let pass = try FA.sineGainDB("sonique.notchFilter", ["frequency": 1000, "q": 1], frequency: 200)
        #expect(abs(pass) < 0.5, "\(pass)")
    }

    @Test func passFiltersMatchSlope() throws {
        // Butterworth: one octave further into the stopband adds ≈ 6·N dB.
        for (choice, order) in [(0, 1), (1, 2), (2, 4), (3, 6), (4, 8)] {
            let lp = PassFilterProcessor.design(highPass: false, try FA.params("sonique.lowPassFilter", ["frequency": 250, "rolloff": Double(choice)]), sampleRate: FA.sr)
            let a1 = lp.magnitudeDB(at: 1000, sampleRate: FA.sr), a2 = lp.magnitudeDB(at: 2000, sampleRate: FA.sr)
            #expect(abs((a1 - a2) - 6 * Double(order)) < 1, "LP order \(order): \(a1 - a2)")
            #expect(abs(lp.magnitudeDB(at: 250, sampleRate: FA.sr) + 3.01) < 0.05)
            let hp = PassFilterProcessor.design(highPass: true, try FA.params("sonique.highPassFilter", ["frequency": 4000, "rolloff": Double(choice)]), sampleRate: FA.sr)
            let h1 = hp.magnitudeDB(at: 1000, sampleRate: FA.sr), h2 = hp.magnitudeDB(at: 500, sampleRate: FA.sr)
            #expect(abs((h1 - h2) - 6 * Double(order)) < 1, "HP order \(order): \(h1 - h2)")
        }
        // Processed audio agrees with the design: 24 dB/oct low-pass at 1 kHz, tone at 2 kHz.
        let measured = try FA.sineGainDB("sonique.lowPassFilter", ["frequency": 1000, "rolloff": 2], frequency: 2000)
        #expect(abs(measured - -24.1) < 0.5, "\(measured)")
        let passband = try FA.sineGainDB("sonique.highPassFilter", ["frequency": 100, "rolloff": 4], frequency: 2000)
        #expect(abs(passband) < 0.1)
    }

    @Test func classicFiltersCutoffBehaviour() throws {
        let sr = FA.sr
        for order in 1...10 {
            for hp in [false, true] {
                let bw = DynamicsKit.ClassicFilterDesign.sections(family: .butterworth, highPass: hp, order: order, cutoff: 2000, sampleRate: sr)
                let bwDB = bw.reduce(0) { $0 + $1.magnitudeDB(at: 2000, sampleRate: sr) }
                #expect(abs(bwDB + 3.0103) < 0.02, "BW order \(order) hp \(hp): \(bwDB)")
                let c1 = DynamicsKit.ClassicFilterDesign.sections(family: .chebyshevI, highPass: hp, order: order, cutoff: 2000, sampleRate: sr, passbandRippleDB: 1)
                let c1DB = c1.reduce(0) { $0 + $1.magnitudeDB(at: 2000, sampleRate: sr) }
                #expect(abs(c1DB + 1) < 0.02, "Cheby I order \(order) hp \(hp): \(c1DB)")
                // Passband ripple stays within [−1, 0] dB.
                for f in stride(from: hp ? 2100.0 : 50, through: hp ? 20_000 : 1950, by: 50) {
                    let v = c1.reduce(0) { $0 + $1.magnitudeDB(at: f, sampleRate: sr) }
                    #expect(v <= 0.01 && v >= -1.01, "Cheby I ripple \(order) at \(f): \(v)")
                }
                let c2 = DynamicsKit.ClassicFilterDesign.sections(family: .chebyshevII, highPass: hp, order: order, cutoff: 2000, sampleRate: sr, stopbandAttenuationDB: 40)
                let c2DB = c2.reduce(0) { $0 + $1.magnitudeDB(at: 2000, sampleRate: sr) }
                #expect(abs(c2DB + 40) < 0.05, "Cheby II order \(order) hp \(hp): \(c2DB)")
                // Low orders spend their whole passband reaching −40 dB; check the steeper ones.
                if order >= 4 {
                    let pass = c2.reduce(0) { $0 + $1.magnitudeDB(at: hp ? 22_000 : 10, sampleRate: sr) }
                    #expect(abs(pass) < 0.05, "Cheby II passband \(order) hp \(hp): \(pass)")
                }
            }
        }
        // Chebyshev II stopband never rises above −attenuation.
        let c2 = DynamicsKit.ClassicFilterDesign.sections(family: .chebyshevII, highPass: false, order: 6, cutoff: 2000, sampleRate: sr, stopbandAttenuationDB: 50)
        for f in stride(from: 2000.0, through: 23_000, by: 100) {
            #expect(c2.reduce(0) { $0 + $1.magnitudeDB(at: f, sampleRate: sr) } <= -49.9)
        }
        let processed = try FA.sineGainDB("sonique.classicFilters", ["type": 1, "subtype": 0, "order": 6, "cutoff": 1000, "passbandRipple": 0.5], frequency: 4000)
        #expect(processed < -50)
    }

    @Test func filterCurveEQMatchesCurveAtPoints() throws {
        let curve = [CurvePoint(x: 200, y: -6), CurvePoint(x: 1000, y: 6), CurvePoint(x: 5000, y: 0), CurvePoint(x: 10_000, y: -9)]
        var p = try FA.params("sonique.filterCurveEQ")
        p.set("curve", curve)
        let d = try FA.descriptor("sonique.filterCurveEQ")
        for pt in curve + [CurvePoint(x: 2000, y: 6 - 6 * log(2) / log(5))] {
            let x = Signal.sine(pt.x, sampleRate: FA.sr, count: 48_000, amplitude: 0.25)
            let y = try Signal.run(d.makeOffline(p), [x], sampleRate: FA.sr)[0]
            let g = FA.db(FA.rms(y[12_000..<36_000]) / FA.rms(x[12_000..<36_000]))
            #expect(abs(g - pt.y) < 0.5, "at \(pt.x) Hz: \(g) vs \(pt.y)")
        }
        // Linear-phase: a delayed impulse stays centred (latency fully compensated).
        var imp = [Float](repeating: 0, count: 20_000)
        imp[10_000] = 1
        let h = try Signal.run(d.makeOffline(p), [imp], sampleRate: FA.sr)[0]
        let peak = h.indices.max { abs(h[$0]) < abs(h[$1]) }
        #expect(peak == 10_000)
        #expect(abs(h[9990] - h[10_010]) < 1e-5)
    }

    @Test func graphicEQFlatIsUnity() throws {
        let x = FA.noise(30_000, amplitude: 0.5)
        let y = try FA.offline("sonique.graphicEQ", [:], [x, x])
        #expect(y[0].count == x.count)
        var err: Float = 0
        for i in x.indices { err = max(err, abs(y[0][i] - x[i]), abs(y[1][i] - x[i])) }
        #expect(err < 1e-5, "\(err)")
        // A +12 dB band at 1 kHz boosts a 1 kHz tone by ≈ 12 dB.
        let g = try FA.sineGainDB("sonique.graphicEQ", ["bandCount": 0, "band1000": 12], frequency: 1000)
        #expect(abs(g - 12) < 0.5, "\(g)")
    }

    @Test func filterCurveXMLRoundTripAndFactoryCurves() throws {
        let xml = DynamicsKit.FilterCurve.audacityXML(DynamicsKit.FilterCurve.factoryCurves)
        let parsed = try DynamicsKit.FilterCurve.parseAudacityXML(Data(xml.utf8))
        #expect(parsed.count == 10)
        #expect(parsed.map(\.name) == DynamicsKit.FilterCurve.factoryCurves.map(\.name))
        for (a, b) in zip(parsed, DynamicsKit.FilterCurve.factoryCurves) {
            #expect(a.points.count == b.points.count)
            for (pa, pb) in zip(a.points, b.points) { #expect(abs(pa.x - pb.x) < 1e-9 && abs(pa.y - pb.y) < 1e-9) }
        }
        let riaa = try #require(DynamicsKit.FilterCurve.factoryCurves.first { $0.name == "RIAA" })
        #expect(abs(riaa.gainDB(at: 1000)) < 0.1)
        #expect(abs(riaa.gainDB(at: 20) - 19.3) < 0.3)
        let d = try FA.descriptor("sonique.filterCurveEQ")
        #expect(d.factoryPresets.count == 10)
        #expect(d.response?(d.factoryPresets[1].parameters, FA.sr).points.isEmpty == false)
    }

    @Test func bassTrebleShelvesAndLinkedVolume() throws {
        let p = try FA.params("sonique.bassAndTreble", ["bass": 12, "treble": -6, "gain": 0, "link": 0])
        let d = BassTrebleProcessor.design(p, FA.sr)
        #expect(abs(d.magnitudeDB(at: 25, sampleRate: FA.sr) - 12) < 0.5)
        #expect(abs(d.magnitudeDB(at: 20_000, sampleRate: FA.sr) + 6) < 0.6)
        let linked = BassTrebleProcessor.design(try FA.params("sonique.bassAndTreble", ["bass": 12, "treble": -6, "gain": 0, "link": 1]), FA.sr)
        #expect(abs(20 * log10(linked.gain) - (-6 + 1.5)) < 1e-9)
        let g = try FA.sineGainDB("sonique.bassAndTreble", ["bass": 0, "treble": 0, "gain": -6], frequency: 1000)
        #expect(abs(g + 6) < 0.01)
    }

    @Test func shelfFilterReachesGain() throws {
        let low = ShelfFilterProcessor.design(try FA.params("sonique.shelfFilter", ["type": 0, "frequency": 500, "gain": 9]), FA.sr)
        #expect(abs(low.magnitudeDB(at: 20, sampleRate: FA.sr) - 9) < 0.1)
        #expect(abs(low.magnitudeDB(at: 500, sampleRate: FA.sr) - 4.5) < 0.1)
        #expect(abs(low.magnitudeDB(at: 15_000, sampleRate: FA.sr)) < 0.1)
        let high = ShelfFilterProcessor.design(try FA.params("sonique.shelfFilter", ["type": 1, "frequency": 4000, "gain": -12]), FA.sr)
        #expect(abs(high.magnitudeDB(at: 20_000, sampleRate: FA.sr) + 12) < 0.5)
    }
}
