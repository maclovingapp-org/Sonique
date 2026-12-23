import Foundation
import Testing
@testable import SoniqueDSP

@Suite struct RealtimeParityTests {
    static let realtimeIDs = [
        "sonique.echo", "sonique.reverb", "sonique.distortion", "sonique.phaser", "sonique.wahwah",
        "sonique.tremolo", "sonique.chorus", "sonique.flanger", "sonique.stereoWidener",
    ]

    static func input() -> [[Float]] {
        let n = 24_000
        var l = FB.sine(330, seconds: 0.5, amplitude: 0.4)
        var r = FB.sine(523, seconds: 0.5, amplitude: 0.4)
        let noise = FB.noise(count: n, amplitude: 0.05)
        for i in 0..<n {
            l[i] += noise[i]
            r[i] -= noise[i]
        }
        return [l, r]
    }

    @Test(arguments: realtimeIDs)
    func offlineMatchesRealtimeForAnyBlockSize(id: String) throws {
        let d = try FB.descriptor(id)
        #expect(d.isRealtimeCapable)
        let x = Self.input()
        var p = d.defaultParameters
        if id == "sonique.echo" { p.set("delay", 0.05) }
        let offline = try Signal.run(d.makeOffline(p), x, chunk: 3_000)
        let rtFactory = try #require(d.makeRealtime)
        for blocks in [[1], [7, 1, 64, 511, 4_096, 333, 2, 1_024], [4_096]] {
            let rt = FB.runRealtime(rtFactory(p), x, blocks: blocks)
            for c in 0..<2 {
                #expect(offline[c].count == x[c].count)
                var maxDiff: Float = 0
                var maxAbs: Float = 0
                for i in 0..<x[c].count {
                    maxDiff = max(maxDiff, abs(offline[c][i] - rt[c][i]))
                    maxAbs = max(maxAbs, abs(rt[c][i]))
                }
                #expect(maxDiff < 1e-5, "\(id) ch\(c) blocks \(blocks.count): diff \(maxDiff)")
                #expect(maxAbs.isFinite && maxAbs < 10, "\(id) unstable: \(maxAbs)")
            }
        }
    }

    @Test func parameterChangesAreHonouredLive() throws {
        let d = try FB.descriptor("sonique.tremolo")
        let rt = try #require(d.makeRealtime?(d.defaultParameters))
        var p = d.defaultParameters
        p.set("wet", 100)
        rt.setParameters(p)
        let y = FB.runRealtime(rt, [[Float](repeating: 1, count: 48_000)], blocks: [256])
        #expect((y[0].min() ?? 1) < 0.01)
    }
}

@Suite struct DistortionAndModulationTests {
    @Test func hardClipNeverExceedsThreshold() throws {
        let x = FB.sine(200, seconds: 0.5, amplitude: 1)
        for threshold in [-3.0, -6, -12, -20] {
            let y = try FB.apply("sonique.distortion", [x], ["type": 0, "threshold": threshold, "param1": 50, "param2": 0])
            let limit = Float(Decibels.toLinear(threshold))
            let peak = y[0].map(abs).max() ?? 0
            #expect(peak <= limit + 1e-6, "\(threshold) dB: \(peak) > \(limit)")
            #expect(peak > limit * 0.99)
        }
    }

    @Test func everyDistortionTypeIsFiniteAndOdd() throws {
        let x = FB.sine(200, seconds: 0.2, amplitude: 0.8)
        for type in 0..<Distortion.Kind.allCases.count {
            let y = try FB.apply("sonique.distortion", [x], ["type": Double(type)])
            #expect(y[0].allSatisfy { $0.isFinite && abs($0) < 4 }, "type \(type)")
            let d = try FB.descriptor("sonique.distortion")
            let params = try FB.processorParams(["type": Double(type)])
            let curve = try #require(d.response?(params, FB.sr))
            #expect(curve.points.count > 100)
        }
    }

    @Test func tremoloDepth() throws {
        let x = [Float](repeating: 1, count: 48_000)
        for wet in [40.0, 100] {
            let y = try FB.apply("sonique.tremolo", [x], ["wet": wet, "frequency": 4])
            let lo = Double(y[0].min() ?? 0), hi = Double(y[0].max() ?? 0)
            #expect(abs(lo - (1 - wet / 100)) < 1e-3, "min \(lo)")
            #expect(abs(hi - 1) < 1e-3, "max \(hi)")
        }
        // Sine at 0° starts at its trough.
        let y = try FB.apply("sonique.tremolo", [x], ["wet": 50, "frequency": 4, "phase": 0])
        #expect(abs(y[0][0] - 0.5) < 1e-3)
    }

    @Test func phaserAndWahwahChangeTheSignal() throws {
        let x = FB.noise(count: 48_000, amplitude: 0.2)
        for id in ["sonique.phaser", "sonique.wahwah", "sonique.chorus", "sonique.flanger"] {
            let y = try FB.apply(id, [x, x])
            var diff = 0.0
            for i in 0..<x.count { diff += Double(abs(y[0][i] - x[i])) }
            #expect(diff / Double(x.count) > 1e-3, "\(id)")
            // The right channel's LFO is offset, so the channels differ.
            #expect(FB.correlation(y[0], y[1]) < 0.9999, "\(id)")
        }
    }

    @Test func vocoderImposesModulatorEnvelope() throws {
        // Modulator: a tone gated on for the first half only; carrier: white noise.
        let n = 48_000
        var mod = FB.sine(400, seconds: 1)
        for i in (n / 2)..<n { mod[i] = 0 }
        let car = FB.noise(count: n, amplitude: 0.3)
        let y = try FB.apply("sonique.vocoder", [mod, car])
        #expect(y.count == 2 && y[0].count == n)
        #expect(y[0] == y[1])
        let on = FB.rms(y[0][4_800..<19_200]), off = FB.rms(y[0][33_600..<48_000])
        #expect(FB.db(on) - FB.db(off) > 20, "on \(on) off \(off)")
        #expect(abs((y[0].map(abs).max() ?? 0) - 1) < 1e-5)
        // Energy concentrates near the modulator's frequency.
        #expect(FB.toneLevel(y[0][4_800..<19_200], hz: 400) > 3 * FB.toneLevel(y[0][4_800..<19_200], hz: 3_000))
    }
}

extension FB {
    static func processorParams(_ overrides: [String: Double]) throws -> EffectParameters {
        let d = try descriptor("sonique.distortion")
        var p = d.defaultParameters
        for (k, v) in overrides { p.set(k, v) }
        return p
    }
}
