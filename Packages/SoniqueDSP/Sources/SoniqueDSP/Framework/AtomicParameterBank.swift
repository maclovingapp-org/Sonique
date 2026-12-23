import Synchronization

/// Lock-free storage for real-time parameters: the UI thread stores, the audio thread loads.
///
/// Each slot is an `Atomic<UInt64>` holding a `Double` bit pattern, so reads on the audio
/// thread are wait-free and never tear.
public final class AtomicParameterBank: @unchecked Sendable {
    private let storage: UnsafeMutablePointer<Atomic<UInt64>>
    public let count: Int

    public init(count: Int, initial: Double = 0) {
        self.count = count
        storage = .allocate(capacity: max(count, 1))
        for i in 0..<max(count, 1) {
            (storage + i).initialize(to: Atomic(initial.bitPattern))
        }
    }

    deinit {
        storage.deinitialize(count: max(count, 1))
        storage.deallocate()
    }

    @inline(__always)
    public func load(_ index: Int) -> Double {
        Double(bitPattern: storage[index].load(ordering: .relaxed))
    }

    @inline(__always)
    public func store(_ index: Int, _ value: Double) {
        storage[index].store(value.bitPattern, ordering: .relaxed)
    }
}

/// A single lock-free flag/counter shared between threads.
public final class AtomicCounter: @unchecked Sendable {
    private let value: Atomic<Int>
    public init(_ initial: Int = 0) { value = Atomic(initial) }
    @inline(__always) public func load() -> Int { value.load(ordering: .acquiring) }
    @inline(__always) public func store(_ v: Int) { value.store(v, ordering: .releasing) }
    @discardableResult @inline(__always)
    public func add(_ v: Int) -> Int { value.add(v, ordering: .acquiringAndReleasing).newValue }
}

/// A lock-free `Float` published by the audio thread (meters) and read by the UI.
public final class AtomicFloat: @unchecked Sendable {
    private let value: Atomic<UInt32>
    public init(_ initial: Float = 0) { value = Atomic(initial.bitPattern) }
    @inline(__always) public func load() -> Float { Float(bitPattern: value.load(ordering: .relaxed)) }
    @inline(__always) public func store(_ v: Float) { value.store(v.bitPattern, ordering: .relaxed) }
}
