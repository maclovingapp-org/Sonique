import Darwin
import Foundation
import Synchronization

/// Counts heap allocations made by one thread, using libmalloc's `malloc_logger` hook.
///
/// Technique: `malloc_logger` is the global function pointer libmalloc calls on every
/// malloc/calloc/realloc/free when set (it is what MallocStackLogging uses). We look it up
/// with `dlsym`, install a C-convention callback that increments an atomic counter when the
/// allocating thread is the one under test, run the code, and restore the previous value.
/// The callback itself never allocates. Other threads' allocations are ignored, so tests can
/// run in parallel. A positive control (allocating on purpose) verifies the hook is live.
enum AllocationCounter {
    typealias MallocLogger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void

    static let count = Atomic<Int>(0)
    static let targetThread = Atomic<UInt64>(0)
    private static let hookLock = NSLock()

    /// `MALLOC_LOG_TYPE_ALLOCATE` (malloc, calloc, and the allocating half of realloc).
    static let allocateFlag: UInt32 = 2

    private static var loggerSlot: UnsafeMutablePointer<MallocLogger?>? {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return nil }
        return sym.assumingMemoryBound(to: MallocLogger?.self)
    }

    static var isAvailable: Bool { loggerSlot != nil }

    static func currentThreadID() -> UInt64 {
        var tid: UInt64 = 0
        pthread_threadid_np(nil, &tid)
        return tid
    }

    /// Runs `body` on the calling thread and returns how many allocations it made.
    static func allocations(during body: () -> Void) -> Int {
        guard let slot = loggerSlot else { return -1 }
        hookLock.lock()
        defer { hookLock.unlock() }
        // Touch the statics before installing so their lazy initialization is not counted.
        count.store(0, ordering: .relaxed)
        targetThread.store(currentThreadID(), ordering: .relaxed)
        let previous = slot.pointee
        slot.pointee = allocationLogger
        body()
        slot.pointee = previous
        targetThread.store(0, ordering: .relaxed)
        return count.load(ordering: .relaxed)
    }
}

private func allocationLogger(_ type: UInt32, _ arg1: UInt, _ arg2: UInt, _ arg3: UInt, _ result: UInt, _ frames: UInt32) {
    guard type & AllocationCounter.allocateFlag != 0 else { return }
    var tid: UInt64 = 0
    pthread_threadid_np(nil, &tid)
    if tid == AllocationCounter.targetThread.load(ordering: .relaxed) {
        AllocationCounter.count.add(1, ordering: .relaxed)
    }
}
