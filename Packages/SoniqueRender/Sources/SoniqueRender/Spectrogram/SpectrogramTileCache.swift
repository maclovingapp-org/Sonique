import Dispatch
import Foundation
@preconcurrency import Metal
import SoniqueCore
import Synchronization

/// Background spectrogram computation with an LRU tile cache bounded by memory.
///
/// The renderer looks tiles up synchronously every frame (`cachedTile(for:)`, lock-protected,
/// never blocks on computation) and asks for the visible ones with `request(_:group:store:)`.
/// Requests are processed on the actor: each *group* (one clip channel of one lane) keeps only
/// its latest request, so when settings or the viewport change, stale queued work is dropped
/// and in-flight tiles that are no longer wanted are cancelled. Tiles are computed in parallel
/// on detached tasks (one per core) and announced through the ready handler so the view can
/// redraw. Memory-pressure warnings trim the cache to a quarter; critical pressure empties it.
public actor SpectrogramTileCache {
    public static let defaultMemoryLimit = 256 << 20

    /// Device used to create tile textures (nil: tiles keep CPU values only).
    public nonisolated let device: (any MTLDevice)?
    private nonisolated let tiles: TileStore
    private nonisolated let generation = Atomic<UInt64>(0)
    private nonisolated let pressure: DispatchSourceMemoryPressure

    private struct Pending {
        let key: SpectrogramTileKey
        let group: String
        let store: BlockStore
    }

    private var pending: [Pending] = []
    private var inFlight: [SpectrogramTileKey: (task: Task<Void, Never>, group: String)] = [:]
    private var groupGeneration: [String: UInt64] = [:]
    private var readyHandlers: [UUID: @Sendable (SpectrogramTileKey) -> Void] = [:]
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private let maxConcurrent: Int

    /// - Parameters:
    ///   - device: creates `.r16Float` textures for tiles; pass nil for CPU-only use.
    ///   - memoryLimit: LRU budget in bytes (default 256 MB).
    public init(device: (any MTLDevice)? = MTLCreateSystemDefaultDevice(), memoryLimit: Int = SpectrogramTileCache.defaultMemoryLimit) {
        self.device = device
        let store = TileStore(limit: memoryLimit)
        tiles = store
        maxConcurrent = max(2, ProcessInfo.processInfo.activeProcessorCount)
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { [weak source] in
            guard let event = source?.data else { return }
            if event.contains(.critical) { store.trim(toBytes: 0) } else { store.trim(toBytes: store.limit / 4) }
        }
        source.activate()
        pressure = source
    }

    deinit { pressure.cancel() }

    // MARK: Synchronous access (render thread)

    /// A computed tile, if cached (marks it recently used).
    public nonisolated func cachedTile(for key: SpectrogramTileKey) -> SpectrogramTile? { tiles.tile(for: key) }

    /// Bytes currently held by cached tiles.
    public nonisolated var memoryUsage: Int { tiles.bytes }

    /// Number of cached tiles.
    public nonisolated var tileCount: Int { tiles.count }

    /// Evicts least-recently-used tiles down to `bytes`.
    public nonisolated func trim(toBytes bytes: Int) { tiles.trim(toBytes: bytes) }

    /// Replaces the queued work of `group` with `keys` (in priority order). Tiles already cached
    /// or being computed are skipped; in-flight tiles of the group that are no longer requested
    /// are cancelled. Returns immediately.
    public nonisolated func request(_ keys: [SpectrogramTileKey], group: String, store: BlockStore) {
        let gen = generation.add(1, ordering: .relaxed).newValue
        let missing = keys.filter { tiles.contains($0) == false }
        Task { await self.enqueue(missing, group: group, generation: gen, store: store) }
    }

    // MARK: Actor-isolated

    /// Process-wide cache shared by timeline views (tiles are keyed by content, so sharing is safe).
    public static let shared = SpectrogramTileCache()

    /// Registers a handler called (on an arbitrary thread) whenever a tile finishes. Returns a token for removal.
    @discardableResult
    public func addTileReadyHandler(_ handler: @escaping @Sendable (SpectrogramTileKey) -> Void) -> UUID {
        let id = UUID()
        readyHandlers[id] = handler
        return id
    }

    public func removeTileReadyHandler(_ id: UUID) { readyHandlers[id] = nil }

    /// Returns the tile, computing it now if needed (tests, thumbnails, prefetch).
    public func tile(for key: SpectrogramTileKey, store: BlockStore) async -> SpectrogramTile? {
        if let t = tiles.tile(for: key) { return t }
        let device = self.device
        let t = await Task.detached(priority: .userInitiated) {
            SpectrogramTileCache.compute(key, store: store, device: device)
        }.value
        if let t { tiles.insert(t) }
        return t
    }

    /// Suspends until no work is queued or running.
    public func waitUntilIdle() async {
        if pending.isEmpty && inFlight.isEmpty { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    /// Queued plus running tile count.
    public var outstandingCount: Int { pending.count + inFlight.count }

    private func enqueue(_ keys: [SpectrogramTileKey], group: String, generation gen: UInt64, store: BlockStore) {
        if let last = groupGeneration[group], last > gen { return }
        groupGeneration[group] = gen
        pending.removeAll { $0.group == group }
        let wanted = Set(keys)
        for (key, entry) in inFlight where entry.group == group && !wanted.contains(key) {
            entry.task.cancel()
        }
        for key in keys where inFlight[key] == nil && !tiles.contains(key) {
            pending.append(Pending(key: key, group: group, store: store))
        }
        pump()
    }

    private func pump() {
        while inFlight.count < maxConcurrent, !pending.isEmpty {
            let item = pending.removeFirst()
            if inFlight[item.key] != nil || tiles.contains(item.key) { continue }
            let key = item.key, store = item.store, device = self.device
            let task = Task.detached(priority: .userInitiated) { [weak self] in
                let tile = SpectrogramTileCache.compute(key, store: store, device: device)
                await self?.finish(key, tile)
            }
            inFlight[key] = (task, item.group)
        }
        if pending.isEmpty && inFlight.isEmpty {
            let waiters = idleWaiters
            idleWaiters.removeAll()
            for w in waiters { w.resume() }
        }
    }

    private func finish(_ key: SpectrogramTileKey, _ tile: SpectrogramTile?) {
        inFlight[key] = nil
        if let tile {
            tiles.insert(tile)
            for h in readyHandlers.values { h(key) }
        }
        pump()
    }

    nonisolated static func compute(_ key: SpectrogramTileKey, store: BlockStore, device: (any MTLDevice)?) -> SpectrogramTile? {
        let interval = RenderLog.signposter.beginInterval("SpectrogramTile")
        defer { RenderLog.signposter.endInterval("SpectrogramTile", interval) }
        let analyzer = SpectrogramAnalyzer(analysis: key.analysis)
        guard let values = analyzer.computeTile(key, store: store, isCancelled: { Task.isCancelled }) else { return nil }
        return SpectrogramTile(key: key, values: values, device: device)
    }
}

/// Lock-protected LRU of computed tiles, bounded by bytes.
final class TileStore: Sendable {
    private struct State {
        var tiles: [SpectrogramTileKey: (tile: SpectrogramTile, lastUse: UInt64)] = [:]
        var bytes = 0
        var clock: UInt64 = 0
    }

    private let state = Mutex(State())
    let limit: Int

    init(limit: Int) { self.limit = limit }

    func tile(for key: SpectrogramTileKey) -> SpectrogramTile? {
        state.withLock { s in
            guard let e = s.tiles[key] else { return nil }
            s.clock &+= 1
            s.tiles[key] = (e.tile, s.clock)
            return e.tile
        }
    }

    func contains(_ key: SpectrogramTileKey) -> Bool { state.withLock { $0.tiles[key] != nil } }

    func insert(_ tile: SpectrogramTile) {
        state.withLock { s in
            s.clock &+= 1
            if let old = s.tiles[tile.key] { s.bytes -= old.tile.byteSize }
            s.tiles[tile.key] = (tile, s.clock)
            s.bytes += tile.byteSize
            if s.bytes > limit { Self.evict(&s, to: limit) }
        }
    }

    func trim(toBytes bytes: Int) { state.withLock { Self.evict(&$0, to: bytes) } }

    var bytes: Int { state.withLock { $0.bytes } }
    var count: Int { state.withLock { $0.tiles.count } }

    private static func evict(_ s: inout State, to limit: Int) {
        guard s.bytes > limit else { return }
        for (key, e) in s.tiles.sorted(by: { $0.value.lastUse < $1.value.lastUse }) where s.bytes > limit {
            s.tiles[key] = nil
            s.bytes -= e.tile.byteSize
        }
    }
}
