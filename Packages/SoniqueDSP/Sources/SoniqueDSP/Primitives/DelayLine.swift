import Foundation

/// Circular delay line with fractional (linear-interpolated) reads. Real-time safe after init.
public final class DelayLine: @unchecked Sendable {
    private let buffer: UnsafeMutablePointer<Float>
    private let mask: Int
    public let capacity: Int
    private var writePos = 0

    public init(maximumDelay: Int) {
        var c = 1
        while c < maximumDelay + 4 { c <<= 1 }
        capacity = c
        mask = c - 1
        buffer = .allocate(capacity: c)
        buffer.initialize(repeating: 0, count: c)
    }

    deinit { buffer.deallocate() }

    public func reset() {
        buffer.update(repeating: 0, count: capacity)
        writePos = 0
    }

    @inline(__always) public func write(_ x: Float) {
        buffer[writePos] = x
        writePos = (writePos + 1) & mask
    }

    /// Sample written `delay` samples ago (delay ≥ 1).
    @inline(__always) public func read(delay: Int) -> Float {
        buffer[(writePos - delay) & mask]
    }

    /// Fractional-delay read with linear interpolation.
    @inline(__always) public func read(fractionalDelay d: Double) -> Float {
        let i = Int(d)
        let f = Float(d - Double(i))
        let a = buffer[(writePos - i) & mask]
        let b = buffer[(writePos - i - 1) & mask]
        return a + (b - a) * f
    }
}

/// Linear parameter ramp to avoid zipper noise when real-time parameters change.
public struct LinearSmoother: Sendable {
    public private(set) var current: Double
    private var target: Double
    private var step: Double = 0
    private var remaining = 0
    public var rampLength: Int

    public init(_ value: Double = 0, rampLength: Int = 256) {
        current = value
        target = value
        self.rampLength = rampLength
    }

    public mutating func set(_ value: Double) {
        guard value != target else { return }
        target = value
        remaining = max(rampLength, 1)
        step = (target - current) / Double(remaining)
    }

    public mutating func snap(_ value: Double) {
        current = value
        target = value
        remaining = 0
    }

    @inline(__always) public mutating func next() -> Double {
        if remaining > 0 {
            current += step
            remaining -= 1
            if remaining == 0 { current = target }
        }
        return current
    }

    public var isRamping: Bool { remaining > 0 }
}

/// Fast deterministic PRNG (xorshift64*) — safe on the audio thread.
public struct FastRandom: Sendable {
    private var state: UInt64

    public init(seed: UInt64 = 0x9E37_79B9_7F4A_7C15) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }

    @inline(__always) public mutating func next() -> UInt64 {
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        return state &* 2_685_821_657_736_338_717
    }

    /// Uniform in [-1, 1).
    @inline(__always) public mutating func bipolar() -> Float {
        Float(Int64(bitPattern: next()) >> 11) / Float(1 << 52)
    }

    /// Uniform in [0, 1).
    @inline(__always) public mutating func unit() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }

    /// Standard normal (Box–Muller).
    public mutating func gaussian() -> Double {
        let u1 = max(unit(), 1e-300), u2 = unit()
        return sqrt(-2 * log(u1)) * cos(2 * Double.pi * u2)
    }
}
