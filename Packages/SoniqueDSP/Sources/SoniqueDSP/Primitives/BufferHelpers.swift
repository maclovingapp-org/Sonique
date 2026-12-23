import Foundation

// Non-optional base pointers. Sonique forbids force unwraps in shipping code; for an empty
// buffer these return a dangling-but-aligned pointer that is never dereferenced (count == 0).

extension UnsafeBufferPointer {
    /// `baseAddress`, or an aligned sentinel when the buffer is empty.
    @inline(__always) public var base: UnsafePointer<Element> {
        baseAddress ?? UnsafePointer(bitPattern: MemoryLayout<Element>.alignment).unsafelyUnwrapped
    }
}

extension UnsafeMutableBufferPointer {
    /// `baseAddress`, or an aligned sentinel when the buffer is empty.
    @inline(__always) public var base: UnsafeMutablePointer<Element> {
        baseAddress ?? UnsafeMutablePointer(bitPattern: MemoryLayout<Element>.alignment).unsafelyUnwrapped
    }
}

extension UnsafeRawBufferPointer {
    @inline(__always) public var base: UnsafeRawPointer {
        baseAddress ?? UnsafeRawPointer(bitPattern: 16).unsafelyUnwrapped
    }
}

extension Array where Element == Float {
    /// Calls `body` with a non-optional pointer to the storage.
    @inline(__always) public func withBase<R>(_ body: (UnsafePointer<Float>) throws -> R) rethrows -> R {
        try withUnsafeBufferPointer { try body($0.base) }
    }

    @inline(__always) public mutating func withMutableBase<R>(_ body: (UnsafeMutablePointer<Float>) throws -> R) rethrows -> R {
        try withUnsafeMutableBufferPointer { try body($0.base) }
    }
}
