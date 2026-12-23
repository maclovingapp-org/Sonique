import Foundation
import SoniqueCore
import Synchronization

/// Live Audio Unit instances keyed by `EffectInstance.id`.
///
/// Out-of-process instantiation is asynchronous and can take hundreds of milliseconds, so the app
/// preloads every AU in a project (`synchronize(with:)`) when it opens or when a rack changes; the
/// engine's synchronous factory (`makeAudioUnitProcessor`) then just looks instances up. One
/// instance is shared by the rack's processor and the UI (parameters, custom view, presets).
public final class AudioUnitInstancePool: Sendable {
    /// The app-wide pool used by `makeAudioUnitProcessor`.
    public static let shared = AudioUnitInstancePool()

    private struct Entry {
        var reference: AudioUnitReference
        var processor: AudioUnitProcessor
        var handouts: Int
    }

    private struct State {
        var entries: [UUID: Entry] = [:]
        var inFlight: [UUID: Task<AudioUnitProcessor, any Error>] = [:]
        var failures: [UUID: AudioUnitHostError] = [:]
        var disabled: Set<AudioUnitComponentID> = []
        var policy: AudioUnitLoadingPolicy = .outOfProcess
    }

    private let state = Mutex(State())

    public init() {}

    /// How new instances load (default: out of process).
    public var policy: AudioUnitLoadingPolicy {
        get { state.withLock { $0.policy } }
        set { state.withLock { $0.policy = newValue } }
    }

    /// Components the user disabled; the pool refuses to instantiate them.
    public var disabledComponents: Set<AudioUnitComponentID> {
        get { state.withLock { $0.disabled } }
        set { state.withLock { $0.disabled = newValue } }
    }

    // MARK: Loading

    /// Instantiates (or returns the cached) processor for one rack effect. Concurrent calls for the
    /// same ID share one instantiation.
    @discardableResult
    public func preload(instanceID: UUID, reference: AudioUnitReference) async throws -> AudioUnitProcessor {
        let id = AudioUnitComponentID(reference)
        let task: Task<AudioUnitProcessor, any Error> = try state.withLock { s in
            if let entry = s.entries[instanceID], AudioUnitComponentID(entry.reference) == id {
                // Already live: keep the instance (and its unsaved tweaks); remember the latest reference.
                s.entries[instanceID]?.reference = reference
                let processor = entry.processor
                return Task { processor }
            }
            if s.disabled.contains(id) { throw AudioUnitHostError.componentNotFound(id) }
            if let running = s.inFlight[instanceID] { return running }
            let policy = s.policy
            let task = Task<AudioUnitProcessor, any Error> {
                AudioUnitProcessor(host: try await AudioUnitHost.load(reference, policy: policy))
            }
            s.inFlight[instanceID] = task
            return task
        }
        do {
            let processor = try await task.value
            state.withLock { s in
                s.inFlight[instanceID] = nil
                s.failures[instanceID] = nil
                if s.entries[instanceID]?.processor !== processor {
                    s.entries[instanceID] = Entry(reference: reference, processor: processor, handouts: 0)
                }
            }
            return processor
        } catch {
            let typed = (error as? AudioUnitHostError) ?? .instantiationFailed(id, status: -1)
            state.withLock { s in
                s.inFlight[instanceID] = nil
                s.failures[instanceID] = typed
            }
            throw typed
        }
    }

    /// Preloads every AU effect among `instances` concurrently; returns failures by instance ID.
    @discardableResult
    public func preload(_ instances: [EffectInstance]) async -> [UUID: AudioUnitHostError] {
        await withTaskGroup(of: (UUID, AudioUnitHostError?).self) { group in
            for instance in instances {
                guard let reference = instance.audioUnit else { continue }
                group.addTask {
                    do {
                        try await self.preload(instanceID: instance.id, reference: reference)
                        return (instance.id, nil)
                    } catch {
                        return (instance.id, (error as? AudioUnitHostError) ?? .componentNotFound(AudioUnitComponentID(reference)))
                    }
                }
            }
            var failures = [UUID: AudioUnitHostError]()
            for await (id, error) in group { if let error { failures[id] = error } }
            return failures
        }
    }

    /// Loads every AU in the project's track and master racks and releases instances no longer used.
    @discardableResult
    public func synchronize(with project: Project) async -> [UUID: AudioUnitHostError] {
        let instances = project.tracks.flatMap(\.effects) + project.masterEffects
        let live = Set(instances.filter(\.isAudioUnit).map(\.id))
        state.withLock { s in
            for id in s.entries.keys where !live.contains(id) { s.entries[id] = nil }
        }
        return await preload(instances)
    }

    /// Adopts an instance the UI created (e.g. inserted from the browser) under a rack effect ID.
    public func register(_ processor: AudioUnitProcessor, for instanceID: UUID) {
        let reference = processor.host.makeReference()
        state.withLock { $0.entries[instanceID] = Entry(reference: reference, processor: processor, handouts: 0) }
    }

    /// Restores a reference's saved state into the live instance (undo/redo of AU state, revert).
    public func applyState(of reference: AudioUnitReference, to instanceID: UUID) throws(AudioUnitHostError) {
        guard let processor = processor(for: instanceID) else { return }
        try processor.host.restore(reference)
        state.withLock { $0.entries[instanceID]?.reference = reference }
    }

    // MARK: Lookup

    public func processor(for instanceID: UUID) -> AudioUnitProcessor? {
        state.withLock { $0.entries[instanceID]?.processor }
    }

    public func host(for instanceID: UUID) -> AudioUnitHost? { processor(for: instanceID)?.host }

    /// The last load failure for a rack effect (shown as a warning badge in the rack).
    public func failure(for instanceID: UUID) -> AudioUnitHostError? {
        state.withLock { $0.failures[instanceID] }
    }

    public var instanceIDs: Set<UUID> { state.withLock { Set($0.entries.keys) } }

    /// Finds a pooled processor for a bare reference: same component and saved state first, then
    /// same component; among equals the least-handed-out one, so identical units on different
    /// tracks resolve to distinct instances within one graph build.
    public func processor(matching reference: AudioUnitReference) -> AudioUnitProcessor? {
        let id = AudioUnitComponentID(reference)
        return state.withLock { s in
            let candidates = s.entries.filter { AudioUnitComponentID($0.value.reference) == id && !$0.value.processor.isInvalidated }
            let exact = candidates.filter { $0.value.reference.state == reference.state }
            let pool = exact.isEmpty ? candidates : exact
            guard let chosen = pool.min(by: { ($0.value.handouts, $0.key.uuidString) < ($1.value.handouts, $1.key.uuidString) }) else { return nil }
            s.entries[chosen.key]?.handouts += 1
            return chosen.value.processor
        }
    }

    /// Replaces a crashed (or otherwise unusable) instance with a fresh one restored from the last
    /// reference the pool saw for it. The engine must rebuild its graph to pick it up.
    @discardableResult
    public func reload(_ instanceID: UUID) async throws -> AudioUnitProcessor {
        guard let reference = state.withLock({ $0.entries[instanceID]?.reference }) else {
            throw AudioUnitHostError.invalidPreset(String(localized: "no Audio Unit instance \(instanceID.uuidString)"))
        }
        state.withLock { $0.entries[instanceID] = nil }
        return try await preload(instanceID: instanceID, reference: reference)
    }

    /// Rack effects whose unit crashed.
    public var invalidatedInstanceIDs: Set<UUID> {
        state.withLock { Set($0.entries.filter { $0.value.processor.isInvalidated }.keys) }
    }

    // MARK: Eviction

    public func remove(_ instanceID: UUID) {
        state.withLock { s in
            s.entries[instanceID] = nil
            s.failures[instanceID] = nil
            s.inFlight[instanceID]?.cancel()
            s.inFlight[instanceID] = nil
        }
    }

    public func removeAll() {
        state.withLock { s in
            s.entries.removeAll()
            s.failures.removeAll()
            for task in s.inFlight.values { task.cancel() }
            s.inFlight.removeAll()
        }
    }

    /// Resets hand-out counters (call before building a new engine graph from scratch).
    public func beginGraphBuild() {
        state.withLock { s in
            for key in s.entries.keys { s.entries[key]?.handouts = 0 }
        }
    }
}
