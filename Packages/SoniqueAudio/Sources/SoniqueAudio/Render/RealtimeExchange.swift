import Foundation
import Synchronization

/// Publishes immutable objects to one real-time reader without locks on the reader side.
///
/// The reader sees only a raw pointer to the object's plain-old-data view. Publishing is an
/// atomic pointer swap. Retired owners are freed later, on a non-real-time thread, once the
/// reader has acknowledged it no longer uses them: at the start of each cycle the reader
/// announces the pointer it is about to use (`inUse`) and re-validates it (hazard-pointer
/// acknowledgement); it clears `inUse` at the end of the cycle. The reclaimer frees every
/// retired owner whose pointer differs from `inUse`, so the audio thread never releases
/// anything and never waits.
final class RealtimeExchange<Owner: AnyObject & Sendable>: @unchecked Sendable {
    private let current = Atomic<Int>(0)
    private let inUse = Atomic<Int>(0)
    private struct State {
        var owner: Owner?
        var pointer: Int = 0
        var retired: [(pointer: Int, owner: Owner)] = []
    }

    private let state = Mutex(State())

    init() {}

    // MARK: Reader (audio thread)

    /// Begins a cycle: returns the current view pointer (nil when nothing is published).
    @inline(__always) func acquire() -> UnsafeMutableRawPointer? {
        while true {
            let p = current.load(ordering: .sequentiallyConsistent)
            inUse.store(p, ordering: .sequentiallyConsistent)
            if current.load(ordering: .sequentiallyConsistent) == p { return UnsafeMutableRawPointer(bitPattern: p) }
        }
    }

    /// Ends a cycle: the reader no longer touches any published object.
    @inline(__always) func release() { inUse.store(0, ordering: .sequentiallyConsistent) }

    // MARK: Publisher (any non-real-time thread)

    /// Publishes `owner` whose real-time view is `view` (nil owner/view clears).
    /// Returns true when every retired owner could be freed immediately.
    @discardableResult
    func publish(_ owner: Owner?, view: UnsafeMutableRawPointer?) -> Bool {
        let bits = view.map { Int(bitPattern: $0) } ?? 0
        state.withLock { s in
            if let old = s.owner { s.retired.append((s.pointer, old)) }
            s.owner = owner
            s.pointer = bits
            current.store(bits, ordering: .sequentiallyConsistent)
        }
        return reclaim()
    }

    /// Frees retired owners the reader no longer uses. Returns true when none remain.
    @discardableResult
    func reclaim() -> Bool {
        // Owners are released outside the lock (their deinit may do real work).
        var freed: [Owner] = []
        let remaining = state.withLock { s -> Int in
            let used = inUse.load(ordering: .sequentiallyConsistent)
            var keep: [(pointer: Int, owner: Owner)] = []
            for r in s.retired {
                if r.pointer != 0, r.pointer == used { keep.append(r) } else { freed.append(r.owner) }
            }
            s.retired = keep
            return keep.count
        }
        freed.removeAll()
        return remaining == 0
    }

    /// The currently published owner (strong reference, for non-real-time helpers).
    var currentOwner: Owner? { state.withLock { $0.owner } }

    /// Number of owners awaiting reclamation.
    var retiredCount: Int { state.withLock { $0.retired.count } }
}
