import Foundation
import Testing
@testable import SoniqueDSP

@Suite struct FamilyARealtimeConsistencyTests {
    static let familyIDs: Set<String> = Set(EffectRegistry.dynamicsAndFilters.map(\.id))

    static var realtimeIDs: [String] {
        EffectRegistry.dynamicsAndFilters.filter(\.isRealtimeCapable).map(\.id)
    }

    /// A stereo test program with loud bursts, quiet passages and broadband content so
    /// dynamics processors actually engage.
    static let program: [[Float]] = {
        let n = 24_000
        let noise = FA.gaussian(n, sigma: 0.05, seed: 3)
        let l = (0..<n).map { i -> Float in
            let burst: Float = (i / 3000) % 2 == 0 ? 0.9 : 0.01
            return burst * Float(sin(Double(i) * 0.07)) + noise[i] * (burst > 0.5 ? 1 : 0.01) + 0.2 * Float(sin(Double(i) * 0.9))
        }
        let r = l.enumerated().map { i, v in v * 0.7 + 0.1 * Float(sin(Double(i) * 0.013)) }
        return [l, r]
    }()

    /// Parameters that make the effect do something (first factory preset when present).
    static func activeParameters(_ d: EffectDescriptor) -> EffectParameters {
        let presetIndex = ["sonique.graphicEQ": 1, "sonique.filterCurveEQ": 1][d.id] ?? 0
        var p = d.factoryPresets.indices.contains(presetIndex) ? d.factoryPresets[presetIndex].parameters.normalized(for: d.params) : d.defaultParameters
        switch d.id {
        case "sonique.amplify":
            p.set("mode", 0)
            p.set("amplification", -4.5)
        case "sonique.noiseGate":
            p.set("threshold", -10)
            p.set("gateFrequency", 2)
        default:
            break
        }
        return p
    }

    @Test func everyRealtimeEffectIsRegistered() {
        let expected = ["sonique.amplify", "sonique.compressor", "sonique.limiter", "sonique.bassAndTreble", "sonique.filterCurveEQ",
                        "sonique.graphicEQ", "sonique.highPassFilter", "sonique.lowPassFilter", "sonique.notchFilter",
                        "sonique.shelfFilter", "sonique.classicFilters", "sonique.noiseGate", "sonique.deHum", "sonique.deEsser"]
        #expect(Set(Self.realtimeIDs) == Set(expected))
        #expect(Self.familyIDs.count == 28)
        for d in EffectRegistry.dynamicsAndFilters {
            #expect(d.id.hasPrefix("sonique."))
            let p = d.defaultParameters
            if let response = d.response {
                let curve = response(p, FA.sr)
                #expect(!curve.points.isEmpty && curve.points.allSatisfy { $0.x.isFinite && $0.y.isFinite }, "\(d.id) response")
            }
            for preset in d.factoryPresets {
                for key in preset.parameters.values.keys { #expect(d.params.contains { $0.id == key }, "\(d.id) preset \(preset.name) key \(key)") }
            }
        }
    }

    @Test(arguments: realtimeIDs)
    func offlineMatchesRealtime(_ id: String) throws {
        let d = try FA.descriptor(id)
        let make = try #require(d.makeRealtime)
        let p = Self.activeParameters(d)
        let x = Self.program
        let offline = try Signal.run(d.makeOffline(p), x, sampleRate: FA.sr, chunk: 4096)
        let bigChunks = try Signal.run(d.makeOffline(p), x, sampleRate: FA.sr, chunk: 10_000)
        let probe = make(p)
        probe.prepare(sampleRate: FA.sr, maximumFrames: 4096, channelCount: 2)
        let latency = probe.latencyFrames
        let rt = FA.realtime(make(p), x, blocks: [1, 2, 3, 7, 64, 511, 4096, 100, 33], extra: latency)
        var diff: Float = 0, chunkDiff: Float = 0
        for c in 0..<2 {
            #expect(offline[c].count == x[c].count)
            for i in 0..<x[c].count {
                diff = max(diff, abs(offline[c][i] - rt[c][i + latency]))
                chunkDiff = max(chunkDiff, abs(offline[c][i] - bigChunks[c][i]))
                #expect(rt[c][i].isFinite)
            }
        }
        #expect(diff <= 1e-6, "\(id): offline vs realtime differ by \(diff)")
        #expect(chunkDiff <= 1e-6, "\(id): chunk size changes output by \(chunkDiff)")
        // The effect is not a no-op for the chosen parameters (except flat EQ defaults).
        let changed = zip(offline[0], x[0]).contains { abs($0 - $1) > 1e-4 }
        #expect(changed, "\(id) did nothing")
    }

    @Test(arguments: realtimeIDs)
    func stableForEveryFrameCount(_ id: String) throws {
        let d = try FA.descriptor(id)
        let make = try #require(d.makeRealtime)
        let p = Self.activeParameters(d)
        let x = Self.program.map { Array($0[0..<8192]) }
        let reference = FA.realtime(make(p), x, blocks: [4096])
        for size in [1, 2, 3, 5, 16, 127, 256, 1000, 4096] {
            let y = FA.realtime(make(p), x, blocks: [size])
            var diff: Float = 0
            for c in 0..<2 { for i in 0..<y[c].count { diff = max(diff, abs(y[c][i] - reference[c][i])) } }
            #expect(diff <= 1e-6, "\(id) block \(size): \(diff)")
        }
        // Parameter changes while running stay finite and settle.
        let proc = make(p)
        proc.prepare(sampleRate: FA.sr, maximumFrames: 512, channelCount: 2)
        var left = Array(x[0][0..<512]), right = Array(x[1][0..<512])
        for step in 0..<8 {
            proc.setParameters(step % 2 == 0 ? d.defaultParameters : p)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    var table = [l.baseAddress!, r.baseAddress!]
                    table.withUnsafeMutableBufferPointer { proc.process($0.baseAddress!, channelCount: 2, frameCount: 512) }
                }
            }
            #expect(left.allSatisfy(\.isFinite) && right.allSatisfy(\.isFinite))
        }
    }
}
