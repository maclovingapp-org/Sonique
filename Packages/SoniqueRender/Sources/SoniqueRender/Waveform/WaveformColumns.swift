import Dispatch
import Foundation
import SoniqueCore
import SoniqueDSP
import Synchronization

/// A column grid anchored at source sample 0: column k covers `[⌊k·spc⌋, ⌊(k+1)·spc⌋)`.
/// Anchoring to the source (not the screen) makes columns reusable while scrolling and
/// independent of trims.
struct ColumnGrid: Hashable, Sendable {
    /// Samples per column.
    let spc: Double

    @inline(__always) func start(_ k: Int) -> Int64 { Int64((Double(k) * spc).rounded(.down)) }

    /// Columns overlapping samples `[a, b)`.
    func columns(overlapping a: Double, _ b: Double) -> Range<Int> {
        let lo = max(0, Int((a / spc).rounded(.down)))
        let hi = max(lo, Int((b / spc).rounded(.up)))
        return lo..<hi
    }

    /// Bucketed samples-per-column for a desired density: the smallest 2^(n/4) ≥ `samplesPerPixel`,
    /// so columns are at least one pixel wide and at most ~19 % wider.
    static func bucket(samplesPerPixel: Double) -> Double {
        let n = (4 * log2(max(samplesPerPixel, 1))).rounded(.up)
        return pow(2, n / 4)
    }

    /// Columns of at least this many samples use fast (grid-snapped) combination.
    static let fastThreshold: Double = 1024
    var isFast: Bool { spc >= Self.fastThreshold }
}

/// LRU cache of waveform column chunks (512 columns each), keyed by the *content slice* the
/// chunk covers — so edits elsewhere in a sequence, trims, moves and appends while recording
/// never invalidate unaffected chunks.
final class WaveformColumnCache: Sendable {
    static let shared = WaveformColumnCache(byteLimit: 64 << 20)
    static let chunkColumns = 512

    struct Key: Hashable, Sendable {
        let slice: SampleSequence
        let spcBits: UInt64
    }

    struct Job: Sendable {
        let key: Key
        let store: BlockStore
        let grid: ColumnGrid
        let chunk: Int
    }

    private struct State {
        var chunks: [Key: (columns: [WaveColumn], lastUse: UInt64)] = [:]
        var inFlight = Set<Key>()
        var clock: UInt64 = 0
    }

    private let state = Mutex(State())
    let byteLimit: Int
    private var chunkLimit: Int { max(16, byteLimit / (Self.chunkColumns * MemoryLayout<WaveColumn>.stride)) }

    init(byteLimit: Int) { self.byteLimit = byteLimit }

    func key(sequence: SampleSequence, grid: ColumnGrid, chunk: Int) -> Key {
        let a = grid.start(chunk * Self.chunkColumns)
        let b = grid.start((chunk + 1) * Self.chunkColumns)
        return Key(slice: sequence.slice(from: a, count: b - a), spcBits: grid.spc.bitPattern)
    }

    func cached(_ key: Key) -> [WaveColumn]? {
        state.withLock { s in
            s.clock &+= 1
            guard let e = s.chunks[key] else { return nil }
            s.chunks[key] = (e.columns, s.clock)
            return e.columns
        }
    }

    /// Computes one chunk (not cached).
    static func compute(_ job: Job) -> [WaveColumn] {
        let chunkStart = job.grid.start(job.chunk * chunkColumns)
        let combiner = SummaryCombiner(store: job.store, sequence: job.key.slice)
        let fast = job.grid.isFast
        var out = [WaveColumn](repeating: .empty, count: chunkColumns)
        for i in 0..<chunkColumns {
            let k = job.chunk * chunkColumns + i
            let a = job.grid.start(k) - chunkStart, b = job.grid.start(k + 1) - chunkStart
            if a >= combiner.length { break }
            out[i] = combiner.stats(from: a, to: b, fast: fast).column
        }
        return out
    }

    /// Jobs whose chunks are neither cached nor being computed in the background.
    func missing(_ jobs: [Job]) -> [Job] {
        state.withLock { s in jobs.filter { s.chunks[$0.key] == nil && !s.inFlight.contains($0.key) } }
    }

    /// Jobs whose chunks are not cached (including ones being computed in the background).
    func uncached(_ jobs: [Job]) -> [Job] { state.withLock { s in jobs.filter { s.chunks[$0.key] == nil } } }

    /// Whether every job's chunk is cached.
    func allCached(_ jobs: [Job]) -> Bool { state.withLock { s in jobs.allSatisfy { s.chunks[$0.key] != nil } } }

    /// Computes every missing chunk in parallel and inserts it (blocking).
    func ensure(_ jobs: [Job]) {
        let missing = state.withLock { s in jobs.filter { s.chunks[$0.key] == nil } }
        guard !missing.isEmpty else { return }
        insert(Self.computeAll(missing))
    }

    /// Computes missing chunks on a background queue, then calls `completion` (any thread).
    /// Chunks already being computed are not queued twice.
    func ensureInBackground(_ jobs: [Job], completion: @escaping @Sendable () -> Void) {
        let todo = state.withLock { s -> [Job] in
            let t = jobs.filter { s.chunks[$0.key] == nil && !s.inFlight.contains($0.key) }
            for j in t { s.inFlight.insert(j.key) }
            return t
        }
        guard !todo.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            insert(Self.computeAll(todo))
            state.withLock { s in for j in todo { s.inFlight.remove(j.key) } }
            completion()
        }
    }

    private static func computeAll(_ jobs: [Job]) -> [(Key, [WaveColumn])] {
        let interval = RenderLog.signposter.beginInterval("WaveformChunks", "\(jobs.count) chunks")
        defer { RenderLog.signposter.endInterval("WaveformChunks", interval) }
        let results = Mutex([(Key, [WaveColumn])]())
        DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
            let cols = compute(jobs[i])
            results.withLock { $0.append((jobs[i].key, cols)) }
        }
        return results.withLock { $0 }
    }

    private func insert(_ computed: [(Key, [WaveColumn])]) {
        state.withLock { s in
            for (k, c) in computed {
                s.clock &+= 1
                s.chunks[k] = (c, s.clock)
            }
            let limit = chunkLimit
            if s.chunks.count > limit {
                let ordered = s.chunks.sorted { $0.value.lastUse < $1.value.lastUse }
                for (k, _) in ordered.prefix(s.chunks.count - limit * 3 / 4) { s.chunks[k] = nil }
            }
        }
    }

    /// Drops everything (memory pressure).
    func removeAll() { state.withLock { $0.chunks.removeAll() } }

    var chunkCount: Int { state.withLock { $0.chunks.count } }
}

/// Extracts display columns for one channel of a clip.
struct WaveformRequest: Sendable {
    let source: ClipSource
    let channel: Int
    let store: BlockStore
    let grid: ColumnGrid
    /// Columns wanted (already clipped to the screen).
    let columns: Range<Int>
}

enum WaveformExtractor {
    /// Columns for many requests. Missing cache chunks across all requests are computed in parallel
    /// first; columns at the clip's visible edges and over a live recording tail are computed exactly.
    static func columns(_ requests: [WaveformRequest], cache: WaveformColumnCache = .shared) -> [[WaveColumn]] {
        cache.ensure(jobs(for: requests, cache: cache))
        return requests.map { assemble($0, cache: cache) }
    }

    /// Cache chunks needed by the requests (deduplicated).
    static func jobs(for requests: [WaveformRequest], cache: WaveformColumnCache) -> [WaveformColumnCache.Job] {
        var jobs: [WaveformColumnCache.Job] = []
        var seen = Set<WaveformColumnCache.Key>()
        for r in requests where r.channel < r.source.sequences.count && !r.columns.isEmpty {
            let seq = r.source.sequences[r.channel]
            let c0 = r.columns.lowerBound / WaveformColumnCache.chunkColumns
            let c1 = (r.columns.upperBound - 1) / WaveformColumnCache.chunkColumns
            for c in c0...c1 {
                let key = cache.key(sequence: seq, grid: r.grid, chunk: c)
                if seen.insert(key).inserted { jobs.append(.init(key: key, store: r.store, grid: r.grid, chunk: c)) }
            }
        }
        return jobs
    }

    static func assemble(_ r: WaveformRequest, cache: WaveformColumnCache) -> [WaveColumn] {
        var out = [WaveColumn](repeating: .empty, count: r.columns.count)
        guard r.channel < r.source.sequences.count, !r.columns.isEmpty else { return out }
        let seq = r.source.sequences[r.channel]
        let seqLen = seq.length
        let visLo = Int64(r.source.visible.lowerBound.rounded(.down))
        let visHi = Int64(r.source.visible.upperBound.rounded(.up))
        var combiner: SummaryCombiner?
        var chunkIndex = -1
        var chunk: [WaveColumn] = []
        for (i, k) in r.columns.enumerated() {
            let a = r.grid.start(k), b = r.grid.start(k + 1)
            let lo = max(a, visLo), hi = min(b, visHi)
            guard hi > lo else { continue }
            if lo == a && hi == b && b <= seqLen {
                let c = k / WaveformColumnCache.chunkColumns
                if c != chunkIndex {
                    chunkIndex = c
                    let key = cache.key(sequence: seq, grid: r.grid, chunk: c)
                    chunk = cache.cached(key) ?? WaveformColumnCache.compute(.init(key: key, store: r.store, grid: r.grid, chunk: c))
                }
                out[i] = chunk[k - c * WaveformColumnCache.chunkColumns]
                continue
            }
            // Partial column at a trim edge or over the recording tail: exact.
            // Grid boundaries are snapped in fast mode except at chunk edges (see `compute`); an
            // edge column agrees with its cached neighbour on the shared boundary.
            let comb = combiner ?? SummaryCombiner(store: r.store, sequence: seq)
            combiner = comb
            let chunkCols = WaveformColumnCache.chunkColumns
            let snapStart = r.grid.isFast && lo == a && k % chunkCols != 0
            let snapEnd = r.grid.isFast && hi == b && hi <= seqLen && (k + 1) % chunkCols != 0
            var s = comb.stats(from: lo, to: min(hi, seqLen), snapStart: snapStart, snapEnd: snapEnd)
            if let tail = r.source.tail, r.channel < tail.count, hi > seqLen {
                let t = tail[r.channel]
                let ta = Int(max(lo, seqLen) - seqLen), tb = min(Int(hi - seqLen), t.count)
                if tb > ta {
                    t.withUnsafeBufferPointer { SummaryCombiner.rawStats($0.base + ta, tb - ta, &s) }
                }
            }
            out[i] = s.column
        }
        return out
    }
}
