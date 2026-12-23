import Foundation
import SoniqueCore
import Testing
@testable import SoniqueRender

@Suite struct WaveformSummaryTests {
    /// A sequence with two full blocks, a partial block, a silence gap and an unaligned splice.
    func fixture() throws -> (BlockStore, SampleSequence, [Float]) {
        let store = try BlockStore.temporary()
        var data = TestSignal.noise(BlockStore.maxBlockSamples * 2 + 70_001, seed: 7, amp: 0.8)
        data[123_457] = 0.999
        data[1_500_003] = -0.97
        let base = try store.writeSequence(data)
        // Splice: drop an unaligned range and insert unaligned silence.
        let edited = base.replacing(from: 300_017, count: 99_999, with: .silence(length: 5_003))
        var expected = Array(data[0..<300_017])
        expected += [Float](repeating: 0, count: 5_003)
        expected += data[400_016...]
        #expect(edited.length == Int64(expected.count))
        return (store, edited, expected)
    }

    @Test func pyramidCombinationMatchesBruteForce() throws {
        let (store, seq, data) = try fixture()
        let comb = SummaryCombiner(store: store, sequence: seq, pyramids: PyramidCache(byteLimit: 1 << 26))
        let ranges: [(Int, Int)] = [
            (0, 1), (5, 300), (255, 257), (1000, 1000 + 65_536 * 3 + 17), (299_000, 310_000),
            (1_048_000, 1_049_000), (12_345, 2_000_000), (0, data.count), (data.count - 70_000, data.count),
            (65_536, 65_536 * 5), (777_777, 777_777 + 4097),
        ]
        for (a, b) in ranges {
            let s = comb.stats(from: Int64(a), to: Int64(b))
            let brute = bruteStats(data[a..<b])
            #expect(s.count == b - a)
            #expect(s.min == brute.min, "min \(a)..<\(b)")
            #expect(s.max == brute.max, "max \(a)..<\(b)")
            #expect(approx(s.rms, brute.rms), "rms \(a)..<\(b): \(s.rms) vs \(brute.rms)")
        }
    }

    @Test func pyramidLevelsCombineAtEveryZoom() throws {
        let (store, seq, data) = try fixture()
        // Columns at several zoom levels (fine, intermediate, coarse) match brute force exactly.
        for spc in [37.0, 300.5, 5000.0, 70_000.0] {
            let grid = ColumnGrid(spc: spc)
            let comb = SummaryCombiner(store: store, sequence: seq)
            for k in stride(from: 0, to: Int(Double(data.count) / spc) - 1, by: max(1, Int(200_000 / spc))) {
                let a = Int(grid.start(k)), b = Int(grid.start(k + 1))
                let s = comb.stats(from: Int64(a), to: Int64(b))
                let brute = bruteStats(data[a..<b])
                #expect(s.min == brute.min && s.max == brute.max, "spc \(spc) column \(k)")
                #expect(approx(s.rms, brute.rms))
            }
        }
    }

    @Test func fastColumnsPartitionTheSamples() throws {
        let (store, seq, data) = try fixture()
        let grid = ColumnGrid(spc: ColumnGrid.bucket(samplesPerPixel: 3000))
        #expect(grid.isFast)
        let cache = WaveformColumnCache(byteLimit: 1 << 24)
        let src = ClipSource(clip: TimelineClip(clip: Clip(name: "c", start: 0, sampleRate: 48_000, channels: [seq]), color: .zero), projectRate: 48_000)
        let cols = grid.columns(overlapping: 0, Double(data.count))
        let out = WaveformExtractor.columns([WaveformRequest(source: src, channel: 0, store: store, grid: grid, columns: cols)], cache: cache)[0]
        #expect(out.reduce(0) { $0 + Int($1.count) } == data.count)
        #expect(out.map(\.max).max() == data.max())
        #expect(out.map(\.min).min() == data.min())
        // Each fast column differs from its exact range by at most half a summary entry per side.
        for (i, c) in out.enumerated() where c.count > 0 {
            let a = Int(grid.start(i)), b = min(Int(grid.start(i + 1)), data.count)
            let lo = max(0, a - 128), hi = min(data.count, b + 128)
            let wide = bruteStats(data[lo..<hi])
            #expect(c.max <= wide.max && c.min >= wide.min)
            #expect(abs(Int(c.count) - (b - a)) <= 256, "column \(i) [\(a), \(b)) count \(c.count) spc \(grid.spc)")
        }
        // Second request is served from the cache.
        let before = cache.chunkCount
        _ = WaveformExtractor.columns([WaveformRequest(source: src, channel: 0, store: store, grid: grid, columns: cols)], cache: cache)
        #expect(cache.chunkCount == before)
    }

    @Test func trimmedStretchedClipMapsTheRightSamples() throws {
        let store = try BlockStore.temporary()
        let n = 96_000
        let data = TestSignal.ramp(n)
        let seq = try store.writeSequence(data)
        var clip = Clip(name: "r", start: 2.0, sampleRate: 48_000, channels: [seq])
        clip.trimStart = 1_000
        clip.trimEnd = 500
        clip.stretch = 2
        let tc = TimelineClip(clip: clip, color: .zero)
        let src = ClipSource(clip: tc, projectRate: 48_000)
        #expect(!src.usesRenderCache)
        #expect(src.visible == 1_000.0..<95_500.0)
        // Sample 1000 is the first visible sample and sits at the clip start; stretch doubles spacing.
        #expect(abs(src.time(ofSample: 1_000) - clip.start) < 1e-12)
        #expect(abs(src.time(ofSample: 1_100) - (clip.start + 100 * 2 / 48_000)) < 1e-12)
        #expect(abs(src.sample(at: clip.end) - 95_500) < 1e-6)

        let grid = ColumnGrid(spc: 64)
        let cols = grid.columns(overlapping: src.visible.lowerBound, src.visible.upperBound)
        let out = WaveformExtractor.columns([WaveformRequest(source: src, channel: 0, store: store, grid: grid, columns: cols)])[0]
        for (i, k) in cols.enumerated() {
            let a = max(Int(grid.start(k)), 1_000), b = min(Int(grid.start(k + 1)), 95_500)
            guard b > a else {
                #expect(out[i].count == 0)
                continue
            }
            // Ramp: min is the first mapped sample, max the last; trimmed samples never leak in.
            #expect(out[i].min == data[a], "column \(k)")
            #expect(out[i].max == data[b - 1], "column \(k)")
            #expect(Int(out[i].count) == b - a)
        }
    }

    @Test func renderCacheIsDrawnAtProjectRate() throws {
        let store = try BlockStore.temporary()
        let src0 = try store.writeSequence(TestSignal.ramp(48_000))
        let cacheSeq = try store.writeSequence([Float](repeating: 0.25, count: 96_000))
        var clip = Clip(name: "s", start: 1, sampleRate: 48_000, channels: [src0])
        clip.stretch = 2
        clip.trimStart = 4_800
        clip = try clip.withRenderCache(channels: [cacheSeq], projectRate: 48_000)
        #expect(clip.hasValidCache(projectRate: 48_000))
        let src = ClipSource(clip: TimelineClip(clip: clip, color: .zero), projectRate: 48_000)
        #expect(src.usesRenderCache)
        // Cache sample i sits at sourceStart + i / projectRate; the trim hides the first 0.2 s.
        #expect(abs(src.visible.lowerBound - 9_600) < 1e-6)
        #expect(abs(src.visible.upperBound - 96_000) < 1e-6)
        #expect(abs(src.time(ofSample: src.visible.lowerBound) - clip.start) < 1e-12)
        let grid = ColumnGrid(spc: 1000)
        let out = WaveformExtractor.columns([WaveformRequest(source: src, channel: 0, store: store, grid: grid, columns: 10..<20)])[0]
        #expect(out.allSatisfy { $0.min == 0.25 && $0.max == 0.25 })
    }

    @Test func liveTailExtendsTheWaveform() throws {
        let store = try BlockStore.temporary()
        let seq = try store.writeSequence([Float](repeating: 0.1, count: 1_000))
        let clip = Clip(name: "rec", start: 0, sampleRate: 48_000, channels: [seq])
        let tail = [Float](repeating: -0.6, count: 500)
        let src = ClipSource(clip: TimelineClip(clip: clip, color: .zero, liveTail: [tail]), projectRate: 48_000)
        #expect(src.visible.upperBound == 1_500)
        let grid = ColumnGrid(spc: 250)
        let out = WaveformExtractor.columns([WaveformRequest(source: src, channel: 0, store: store, grid: grid, columns: 0..<6)])[0]
        #expect(out[3].max == 0.1 && out[4].min == -0.6 && out[5].count == 250)
    }

    @Test func columnBucketsAreAtLeastOnePixelWide() {
        for spp in [1.0, 1.3, 7.9, 1234.5, 99_999.0] {
            let b = ColumnGrid.bucket(samplesPerPixel: spp)
            #expect(b >= spp - 1e-9 && b < spp * 1.2)
        }
    }
}
