import Darwin
import Foundation
import SoniqueDSP
import Synchronization
import Testing
@testable import SoniquePlugins

/// Counts heap allocations made by one thread through libmalloc's `malloc_logger` hook.
enum AllocationProbe {
    typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
    /// `pthread_self()` of the measured thread as an integer (0 = none).
    static let watchedThread = Atomic<UInt>(0)
    static let allocations = Atomic<Int>(0)
    private static let allocateFlag: UInt32 = 2 // MALLOC_LOG_TYPE_ALLOCATE

    /// Allocations made by the calling thread while `body` runs; nil when the hook is unavailable.
    static func count(_ body: () -> Void) -> Int? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return nil }
        let slot = symbol.assumingMemoryBound(to: Optional<Logger>.self)
        let previous = slot.pointee
        allocations.store(0, ordering: .relaxed)
        watchedThread.store(UInt(bitPattern: pthread_self()), ordering: .releasing)
        slot.pointee = { type, _, _, _, _, _ in
            guard type & AllocationProbe.allocateFlag != 0,
                  AllocationProbe.watchedThread.load(ordering: .acquiring) == UInt(bitPattern: pthread_self()) else { return }
            AllocationProbe.allocations.add(1, ordering: .relaxed)
        }
        body()
        slot.pointee = previous
        watchedThread.store(0, ordering: .releasing)
        return allocations.load(ordering: .relaxed)
    }
}

@Suite(.serialized) struct RealtimeSafetyTests {
    /// The audio-thread path (C trampoline → out-of-process render block → pull-input block) must
    /// not touch the heap. Loops use `while` because an unoptimized `for … in` allocates by itself.
    @Test func processDoesNotAllocate() async throws {
        guard let host = await Fixtures.load(Fixtures.lowpass) else { return }
        let processor = AudioUnitProcessor(host: host)
        processor.prepare(sampleRate: 48_000, maximumFrames: 256, channelCount: 2)
        let frames = 256
        let left = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        let table = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: 2)
        defer {
            left.deallocate()
            right.deallocate()
            table.deallocate()
        }
        table[0] = left
        table[1] = right
        for i in 0..<frames {
            left[i] = sin(Float(i) * 0.1)
            right[i] = left[i]
        }
        let channels = UnsafePointer(table)
        func render(_ cycles: Int) {
            var k = 0
            while k < cycles {
                processor.process(channels, channelCount: 2, frameCount: frames)
                k += 1
            }
        }
        render(8) // Warm-up: the first cycles may set up the connection lazily.

        let processed = AllocationProbe.count { render(200) }
        processor.isBypassed = true
        let bypassed = AllocationProbe.count { render(200) }
        guard let processed, let bypassed else {
            Issue.record("malloc_logger unavailable; allocation check skipped", severity: .warning)
            return
        }
        #expect(processed == 0, "rendering allocated \(processed) times")
        #expect(bypassed == 0, "bypass allocated \(bypassed) times")
        #expect(processor.renderErrorCount == 0)
    }
}
