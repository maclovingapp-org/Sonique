import Foundation
import SoniqueCore
import Synchronization

/// Builds render snapshots on a background queue and publishes them to the engine core.
///
/// Requests are coalesced: while a build runs, newer requests replace the pending one, so a
/// burst of edits (dragging a fader) costs one build per ~build time rather than one per
/// event. After each publish, retired snapshots are reclaimed; if the audio thread still
/// holds one, a one-shot retry is scheduled (no periodic timer).
final class SnapshotService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.macloving.sonique.snapshot", qos: .userInitiated)
    private let builder: SnapshotBuilder
    private struct Request {
        var project: Project
        var store: BlockStore
        var options: SnapshotOptions
    }

    private let pending = Mutex<Request?>(nil)
    private let scheduled = AtomicFlag()
    private let exchangeBox = Mutex<RealtimeExchange<RenderSnapshot>?>(nil)
    private let last = Mutex<Request?>(nil)

    init(factory: @escaping RealtimeEffectFactory) {
        builder = SnapshotBuilder(factory: factory)
    }

    /// Where snapshots are published (the current engine core's exchange).
    func attach(_ exchange: RealtimeExchange<RenderSnapshot>) {
        exchangeBox.withLock { $0 = exchange }
    }

    /// Queues a rebuild (coalesced with other pending requests).
    func request(project: Project, store: BlockStore, options: SnapshotOptions) {
        pending.withLock { $0 = Request(project: project, store: store, options: options) }
        guard !scheduled.load() else { return }
        scheduled.store(true)
        queue.async { [self] in drain() }
    }

    /// Rebuilds from the last request (e.g. after the core was replaced).
    func republish() {
        guard let r = last.withLock({ $0 }) else { return }
        request(project: r.project, store: r.store, options: r.options)
    }

    /// Blocks until every queued build has been published (used before starting playback).
    func flush() { queue.sync {} }

    /// Frees retired snapshots now if possible (called when the output stops).
    func reclaim() {
        queue.async { [self] in _ = exchangeBox.withLock({ $0 })?.reclaim() }
    }

    /// Drops cached block mappings (memory pressure).
    func trimCaches() { queue.async { [self] in builder.trimCaches() } }

    var currentSnapshot: RenderSnapshot? { exchangeBox.withLock { $0 }?.currentOwner }

    private func drain() {
        while true {
            scheduled.store(false)
            guard let r = pending.withLock({ p -> Request? in
                let v = p
                p = nil
                return v
            }) else { return }
            let snapshot = builder.build(project: r.project, store: r.store, options: r.options)
            last.withLock { $0 = r }
            guard let exchange = exchangeBox.withLock({ $0 }) else { continue }
            if !exchange.publish(snapshot, view: UnsafeMutableRawPointer(snapshot.rt)) { scheduleReclaim(exchange, attempt: 0) }
            if !pending.withLock({ $0 != nil }) { return }
            scheduled.store(true)
        }
    }

    private func scheduleReclaim(_ exchange: RealtimeExchange<RenderSnapshot>, attempt: Int) {
        guard attempt < 200 else { return }
        queue.asyncAfter(deadline: .now() + .milliseconds(20)) { [self] in
            if !exchange.reclaim() { scheduleReclaim(exchange, attempt: attempt + 1) }
        }
    }
}
