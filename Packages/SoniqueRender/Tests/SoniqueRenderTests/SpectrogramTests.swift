import Accelerate
import Foundation
import SoniqueCore
import SoniqueDSP
import Synchronization
import Testing
@testable import SoniqueRender

@Suite struct SpectrogramTests {
    func store(_ data: [Float]) throws -> (BlockStore, SampleSequence) {
        let s = try BlockStore.temporary()
        return (s, try s.writeSequence(data))
    }

    @Test(arguments: [WindowFunction.hann, .blackmanHarris, .rectangular])
    func tileColumnEqualsDirectFFT(_ window: WindowFunction) throws {
        let n = 200_000
        var data = TestSignal.sine(n, freq: 1234.5, amp: 0.5)
        let noise = TestSignal.noise(n, seed: 11, amp: 0.05)
        for i in 0..<n { data[i] += noise[i] }
        let (st, seq) = try store(data)
        let analysis = SpectrogramAnalysis(algorithm: .frequencies, windowSize: 1024, window: window, zeroPadding: 2)
        let tileIndex = 1, hop = 128.0
        let key = SpectrogramTileKey(sequence: seq, index: tileIndex, hop: hop, analysis: analysis)
        let values = try #require(SpectrogramAnalyzer(analysis: analysis).computeTile(key, store: st))
        #expect(values.count == analysis.rows * 256)

        // Direct computation for a few columns.
        let fftN = analysis.fftSize
        let fft = RealFFT(size: fftN)
        let w = window.make(size: 1024)
        let sum = w.reduce(0, +)
        for col in [0, 37, 255] {
            let centre = Int((Double(tileIndex * 256 + col) + 0.5) * hop)
            var frame = [Float](repeating: 0, count: fftN)
            for i in 0..<1024 {
                let s = centre - 512 + i
                frame[i] = (s >= 0 && s < n ? data[s] : 0) * w[i]
            }
            var re = [Float](repeating: 0, count: fft.binCount), im = re
            frame.withBase { f in re.withMutableBase { r in im.withMutableBase { fft.forward(f, real: r, imag: $0) } } }
            for k in stride(from: 0, to: analysis.rows, by: 3) {
                let p = 4 * (re[k] * re[k] + im[k] * im[k]) / (sum * sum)
                let db = max(10 * log10(max(p, 1e-20)), -200)
                let got = values[k * 256 + col]
                #expect(abs(got - db) < 1e-3 * max(1, abs(db)), "col \(col) bin \(k): \(got) vs \(db)")
            }
        }
        // The tone peak lands on its bin with ≈ 0 dB for amplitude 0.5 (−6 dB).
        let bin = Int((1234.5 / (48_000 / Double(fftN))).rounded())
        let peak = (bin - 2...bin + 2).map { values[$0 * 256 + 100] }.max() ?? -200
        #expect(abs(peak - (-6.02)) < 1.6)
    }

    @Test func reassignmentSharpensAToneOntoItsFrequency() throws {
        let f0 = 1000.7
        let (st, seq) = try store(TestSignal.sine(100_000, freq: f0, amp: 0.8))
        let analysis = SpectrogramAnalysis(algorithm: .reassignment, windowSize: 2048, window: .hann, zeroPadding: 1)
        let key = SpectrogramTileKey(sequence: seq, index: 0, hop: 128, analysis: analysis)
        let v = try #require(SpectrogramAnalyzer(analysis: analysis).computeTile(key, store: st))
        let binHz = 48_000 / Double(analysis.fftSize)
        let col = 150
        let rows = (0..<analysis.rows).map { v[$0 * 256 + col] }
        let peakRow = try #require(rows.indices.max { rows[$0] < rows[$1] })
        #expect(abs(Double(peakRow) - f0 / binHz) <= 0.6)
        // Energy concentrates: rows two bins away are far weaker than with plain STFT leakage.
        #expect(rows[peakRow] - rows[peakRow + 3] > 40)
    }

    @Test func pitchEACFindsTheFundamental() throws {
        let f0 = 220.0
        var data = [Float](repeating: 0, count: 60_000)
        for h in 1...6 {
            let partial = TestSignal.sine(data.count, freq: f0 * Double(h), amp: 0.5 / Float(h))
            for i in data.indices { data[i] += partial[i] }
        }
        let (st, seq) = try store(data)
        let analysis = SpectrogramAnalysis(algorithm: .pitchEAC, windowSize: 4096, window: .hann, zeroPadding: 1)
        let key = SpectrogramTileKey(sequence: seq, index: 0, hop: 64, analysis: analysis)
        let v = try #require(SpectrogramAnalyzer(analysis: analysis).computeTile(key, store: st))
        let binHz = 48_000 / Double(analysis.fftSize)
        let col = 200
        // Search 60 Hz … 2 kHz for the strongest periodicity.
        let lo = Int(60 / binHz), hi = Int(2000 / binHz)
        let best = try #require((lo...hi).max { v[$0 * 256 + col] < v[$1 * 256 + col] })
        let hz = Double(best) * binHz
        #expect(abs(hz - f0) / f0 < 0.06, "EAC peak at \(hz) Hz")
    }

    @Test func tileKeysAreContentAddressed() throws {
        let (_, seq) = try store(TestSignal.noise(500_000, seed: 5))
        let a = SpectrogramAnalysis()
        let k1 = SpectrogramTileKey(sequence: seq, index: 3, hop: 256, analysis: a)
        let k2 = SpectrogramTileKey(sequence: seq, index: 3, hop: 256, analysis: a)
        #expect(k1 == k2)
        // An edit after the tile's span leaves the key unchanged.
        let edited = seq.replacing(from: 450_000, count: 10, with: .silence(length: 10))
        #expect(SpectrogramTileKey(sequence: edited, index: 3, hop: 256, analysis: a) == k1)
        var b = a
        b.windowSize = 4096
        #expect(SpectrogramTileKey(sequence: seq, index: 3, hop: 256, analysis: b) != k1)
        #expect(SpectrogramAnalysis(windowSize: 32_768, zeroPadding: 4).rows == 16_384)
    }

    @Test func cacheComputesRequestedTilesAndEvicts() async throws {
        let (st, seq) = try store(TestSignal.noise(400_000, seed: 9, amp: 0.3))
        let analysis = SpectrogramAnalysis(windowSize: 256)
        let tileBytes = analysis.rows * 256 * 4
        let cache = SpectrogramTileCache(device: nil, memoryLimit: tileBytes * 3)
        let keys = (0..<5).map { SpectrogramTileKey(sequence: seq, index: $0, hop: 256, analysis: analysis) }
        let ready = ReadyCounter()
        await cache.addTileReadyHandler { _ in ready.increment() }
        cache.request(keys, group: "g", store: st)
        try await Task.sleep(for: .milliseconds(20))
        await cache.waitUntilIdle()
        #expect(ready.value == 5)
        #expect(cache.tileCount <= 3)
        #expect(cache.memoryUsage <= tileBytes * 3)
        #expect(keys.filter { cache.cachedTile(for: $0) != nil }.count == cache.tileCount)
        #expect(cache.tileCount >= 2)
        cache.trim(toBytes: 0)
        #expect(cache.tileCount == 0)
        let t = await cache.tile(for: keys[0], store: st)
        #expect(t?.values?.count == analysis.rows * 256)
    }

    @Test func settingsChangeCancelsStaleWork() async throws {
        let (st, seq) = try store(TestSignal.noise(2_000_000, seed: 4, amp: 0.3))
        let cache = SpectrogramTileCache(device: nil)
        let slow = SpectrogramAnalysis(windowSize: 16_384)
        let fast = SpectrogramAnalysis(windowSize: 512)
        let stale = (0..<60).map { SpectrogramTileKey(sequence: seq, index: $0, hop: 128, analysis: slow) }
        let fresh = (0..<2).map { SpectrogramTileKey(sequence: seq, index: $0, hop: 128, analysis: fast) }
        cache.request(stale, group: "lane", store: st)
        cache.request(fresh, group: "lane", store: st)
        try await Task.sleep(for: .milliseconds(20))
        await cache.waitUntilIdle()
        #expect(fresh.allSatisfy { cache.cachedTile(for: $0) != nil })
        let staleDone = stale.filter { cache.cachedTile(for: $0) != nil }.count
        #expect(staleDone < stale.count / 2)
    }
}

final class ReadyCounter: Sendable {
    private let count = Mutex(0)
    func increment() { count.withLock { $0 += 1 } }
    var value: Int { count.withLock { $0 } }
}

