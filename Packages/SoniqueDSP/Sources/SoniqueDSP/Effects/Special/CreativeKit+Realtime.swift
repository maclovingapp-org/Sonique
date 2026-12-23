import Foundation

extension CreativeKit {
    /// Maps an effect's numeric parameters onto an `AtomicParameterBank` by index.
    ///
    /// `store` runs on the UI/control thread; the audio thread reads with `value(_:)` and uses
    /// `generation` to notice changes (for derived state such as tables and filter coefficients).
    final class RealtimeParameters: @unchecked Sendable {
        let ids: [String]
        private let bank: AtomicParameterBank
        private let counter = AtomicCounter(0)

        init(specs: [ParamSpec]) {
            ids = specs.map(\.id)
            bank = AtomicParameterBank(count: specs.count)
            store(EffectParameters.defaults(for: specs).normalized(for: specs))
        }

        func store(_ parameters: EffectParameters) {
            for (i, id) in ids.enumerated() { bank.store(i, parameters.number(id, bank.load(i))) }
            counter.add(1)
        }

        @inline(__always) func value(_ index: Int) -> Double { bank.load(index) }

        /// Increments whenever `store` publishes new values.
        @inline(__always) var generation: Int { counter.load() }
    }

    /// Heap buffer with manual lifetime, safe to touch on the audio thread (no ARC traffic).
    struct RawBuffer {
        private(set) var pointer: UnsafeMutablePointer<Float>
        private(set) var capacity: Int

        init(capacity: Int) {
            self.capacity = max(capacity, 1)
            pointer = .allocate(capacity: self.capacity)
            pointer.initialize(repeating: 0, count: self.capacity)
        }

        func clear() { pointer.update(repeating: 0, count: capacity) }

        func free() { pointer.deallocate() }
    }

    /// Circular delay buffer with fractional (linear) reads — a value type over a `RawBuffer`.
    struct RTDelay {
        private let buffer: RawBuffer
        private let size: Int
        private var write = 0

        init(maximumDelay: Int) {
            size = max(maximumDelay + 4, 8)
            buffer = RawBuffer(capacity: size)
        }

        func free() { buffer.free() }

        mutating func clear() {
            buffer.clear()
            write = 0
        }

        @inline(__always) mutating func push(_ x: Float) {
            buffer.pointer[write] = x
            write += 1
            if write == size { write = 0 }
        }

        /// Sample written `delay` pushes ago (1 = the most recent), linearly interpolated.
        @inline(__always) func read(_ delay: Double) -> Float {
            let d = min(max(delay, 1), Double(size - 2))
            let i = Int(d)
            let f = Float(d - Double(i))
            var a = write - i
            if a < 0 { a += size }
            var b = a - 1
            if b < 0 { b += size }
            return buffer.pointer[a] + (buffer.pointer[b] - buffer.pointer[a]) * f
        }

        @inline(__always) func read(integer delay: Int) -> Float {
            var a = write - min(max(delay, 1), size - 1)
            if a < 0 { a += size }
            return buffer.pointer[a]
        }
    }
}
