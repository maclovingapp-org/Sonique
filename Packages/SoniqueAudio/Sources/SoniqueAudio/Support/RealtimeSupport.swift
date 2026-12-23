import Foundation
import Synchronization

/// Wait-free single-producer / single-consumer queue of plain-old-data values.
///
/// Used for transport commands (main → I/O thread) and dropout events (input callback →
/// writer thread). Storage is preallocated; neither side allocates, locks or blocks.
final class SPSCQueue<Element: BitwiseCopyable>: @unchecked Sendable {
    private let storage: UnsafeMutablePointer<Element>
    private let capacity: Int
    private let mask: Int
    private let head = Atomic<Int>(0)
    private let tail = Atomic<Int>(0)

    /// - Parameter capacity: rounded up to a power of two.
    init(capacity: Int) {
        var c = 2
        while c < capacity { c <<= 1 }
        self.capacity = c
        mask = c - 1
        storage = .allocate(capacity: c)
    }

    deinit { storage.deallocate() }

    /// Enqueues `value`; returns false when the queue is full (producer side only).
    @discardableResult
    func push(_ value: Element) -> Bool {
        let h = head.load(ordering: .relaxed)
        let t = tail.load(ordering: .acquiring)
        guard h - t < capacity else { return false }
        (storage + (h & mask)).initialize(to: value)
        head.store(h + 1, ordering: .releasing)
        return true
    }

    /// Dequeues the oldest value (consumer side only).
    func pop() -> Element? {
        let t = tail.load(ordering: .relaxed)
        let h = head.load(ordering: .acquiring)
        guard t < h else { return nil }
        let value = storage[t & mask]
        tail.store(t + 1, ordering: .releasing)
        return value
    }

    /// The oldest value without removing it (consumer side only).
    func peek() -> Element? {
        let t = tail.load(ordering: .relaxed)
        let h = head.load(ordering: .acquiring)
        guard t < h else { return nil }
        return storage[t & mask]
    }

    var isEmpty: Bool { head.load(ordering: .acquiring) == tail.load(ordering: .acquiring) }
}

/// A non-generic integer range for audio-thread loops.
///
/// In unoptimized builds `for i in 0..<n` runs through unspecialized standard-library
/// generics whose `Collection.subscript` read coroutine heap-allocates its frame on every
/// iteration. Real-time code iterates with this concrete iterator instead, which never
/// allocates in any build configuration and compiles to the same loop when optimized.
struct RTRange: Sequence, IteratorProtocol {
    private var current: Int
    private let end: Int

    @inline(__always) init(_ start: Int, _ end: Int) {
        current = start
        self.end = end
    }

    @inline(__always) func makeIterator() -> RTRange { self }

    @inline(__always) mutating func next() -> Int? {
        guard current < end else { return nil }
        let value = current
        current += 1
        return value
    }
}

/// A lock-free `Double` (bit pattern in an `Atomic<UInt64>`).
final class AtomicDouble: @unchecked Sendable {
    private let bits: Atomic<UInt64>
    init(_ value: Double = 0) { bits = Atomic(value.bitPattern) }
    @inline(__always) func load() -> Double { Double(bitPattern: bits.load(ordering: .relaxed)) }
    @inline(__always) func store(_ value: Double) { bits.store(value.bitPattern, ordering: .relaxed) }
}

/// A lock-free boolean flag.
final class AtomicFlag: @unchecked Sendable {
    private let value: Atomic<Bool>
    init(_ initial: Bool = false) { value = Atomic(initial) }
    @inline(__always) func load() -> Bool { value.load(ordering: .acquiring) }
    @inline(__always) func store(_ v: Bool) { value.store(v, ordering: .releasing) }
    /// Returns the old value and clears the flag.
    @inline(__always) func take() -> Bool { value.exchange(false, ordering: .acquiringAndReleasing) }
}

/// Publishes the play position from the I/O thread with a sequence lock: the writer never
/// waits; readers retry on the rare torn read. Values are consistent as a group.
final class PlayheadPublisher: @unchecked Sendable {
    /// Timeline position (project samples) audible at `hostTime`, before output latency.
    struct Reading: Sendable, Equatable {
        var sample: Double
        var hostTime: UInt64
        /// Timeline samples advanced per second of wall-clock time (0 when not moving).
        var samplesPerSecond: Double
    }

    private let sequence = Atomic<UInt64>(0)
    private let sample = Atomic<UInt64>(0)
    private let host = Atomic<UInt64>(0)
    private let rate = Atomic<UInt64>(0)

    /// Writer side (one thread only).
    func publish(sample s: Double, hostTime: UInt64, samplesPerSecond: Double) {
        let seq = sequence.load(ordering: .relaxed)
        sequence.store(seq &+ 1, ordering: .relaxed)
        atomicMemoryFence(ordering: .releasing)
        sample.store(s.bitPattern, ordering: .relaxed)
        host.store(hostTime, ordering: .relaxed)
        rate.store(samplesPerSecond.bitPattern, ordering: .relaxed)
        sequence.store(seq &+ 2, ordering: .releasing)
    }

    func read() -> Reading {
        while true {
            let s1 = sequence.load(ordering: .acquiring)
            if s1 & 1 == 1 { continue }
            let r = Reading(
                sample: Double(bitPattern: sample.load(ordering: .relaxed)),
                hostTime: host.load(ordering: .relaxed),
                samplesPerSecond: Double(bitPattern: rate.load(ordering: .relaxed)))
            atomicMemoryFence(ordering: .acquiring)
            if sequence.load(ordering: .relaxed) == s1 { return r }
        }
    }
}

/// Host-clock conversions (`mach_absolute_time` ticks ↔ seconds).
enum HostClock {
    static let ticksPerSecond: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return 1e9 * Double(info.denom) / Double(info.numer)
    }()

    @inline(__always) static func now() -> UInt64 { mach_absolute_time() }

    @inline(__always) static func seconds(_ ticks: UInt64) -> Double { Double(ticks) / ticksPerSecond }

    @inline(__always) static func ticks(seconds: Double) -> UInt64 { UInt64(max(seconds, 0) * ticksPerSecond) }
}

/// Bump allocator for the plain-old-data parts of a render snapshot. Everything is freed
/// together when the snapshot is reclaimed (off the audio thread).
final class SnapshotArena {
    private var chunks: [UnsafeMutableRawPointer] = []

    /// Uninitialized storage for `count` values (at least one).
    func allocate<T>(_ type: T.Type, count: Int) -> UnsafeMutablePointer<T> {
        let n = max(count, 1)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: n * MemoryLayout<T>.stride, alignment: max(MemoryLayout<T>.alignment, 16))
        chunks.append(raw)
        return raw.bindMemory(to: T.self, capacity: n)
    }

    /// Storage initialized from an array.
    func copy<T>(_ values: [T]) -> UnsafeMutablePointer<T> {
        let p = allocate(T.self, count: values.count)
        for (i, v) in values.enumerated() { (p + i).initialize(to: v) }
        return p
    }

    deinit { for c in chunks { c.deallocate() } }
}

/// Planar Float scratch buffers owned by one thread.
final class PlanarBuffer: @unchecked Sendable {
    let channelCount: Int
    let capacity: Int
    private let storage: UnsafeMutablePointer<Float>
    /// Table of channel pointers suitable for `RealtimeProcessor.process`.
    let pointers: UnsafeMutablePointer<UnsafeMutablePointer<Float>>

    init(channels: Int, capacity: Int) {
        channelCount = max(channels, 1)
        self.capacity = max(capacity, 1)
        storage = .allocate(capacity: channelCount * self.capacity)
        storage.initialize(repeating: 0, count: channelCount * self.capacity)
        pointers = .allocate(capacity: channelCount)
        for c in RTRange(0, channelCount) { (pointers + c).initialize(to: storage + c * self.capacity) }
    }

    deinit {
        storage.deallocate()
        pointers.deallocate()
    }

    @inline(__always) subscript(channel: Int) -> UnsafeMutablePointer<Float> { pointers[channel] }

    func zero(frames: Int, channels: Int? = nil) {
        for c in RTRange(0, min(channels ?? channelCount, channelCount)) { pointers[c].update(repeating: 0, count: min(frames, capacity)) }
    }
}

/// A value shared between threads behind a mutex (never used on the audio thread).
final class LockedBox<Value: Sendable>: Sendable {
    private let storage: Mutex<Value>
    init(_ value: Value) { storage = Mutex(value) }
    var value: Value {
        get { storage.withLock { $0 } }
        set { storage.withLock { $0 = newValue } }
    }
}
