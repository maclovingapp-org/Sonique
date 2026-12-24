import Foundation

/// Appends fixed-width integers and strings in either byte order (container writers).
struct ByteWriter {
    var data = Data()

    init(capacity: Int = 0) { data.reserveCapacity(capacity) }

    var count: Int { data.count }

    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func bytes(_ b: Data) { data.append(b) }
    mutating func bytes(_ b: [UInt8]) { data.append(contentsOf: b) }
    mutating func zeros(_ n: Int) { if n > 0 { data.append(Data(count: n)) } }

    mutating func u16le(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u32le(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u64le(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u16be(_ v: UInt16) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    mutating func u24be(_ v: UInt32) { u8(UInt8((v >> 16) & 0xFF)); u8(UInt8((v >> 8) & 0xFF)); u8(UInt8(v & 0xFF)) }
    mutating func u32be(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    mutating func u64be(_ v: UInt64) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    mutating func i16le(_ v: Int16) { u16le(UInt16(bitPattern: v)) }
    mutating func i32le(_ v: Int32) { u32le(UInt32(bitPattern: v)) }
    mutating func f32le(_ v: Float) { u32le(v.bitPattern) }
    mutating func f64le(_ v: Double) { u64le(v.bitPattern) }

    /// Four-character code (Latin-1, so "©nam" is written as A9 6E 61 6D).
    mutating func fourCC(_ s: String) {
        var b = Array(s.unicodeScalars.prefix(4).map { UInt8(truncatingIfNeeded: $0.value) })
        while b.count < 4 { b.append(0x20) }
        data.append(contentsOf: b)
    }

    /// Fixed-width ASCII/UTF-8 field padded with zeros.
    mutating func fixedString(_ s: String, length: Int) {
        let b = Array(s.utf8.prefix(length))
        data.append(contentsOf: b)
        zeros(length - b.count)
    }

    mutating func patchU32le(at offset: Int, _ v: UInt32) {
        withUnsafeBytes(of: v.littleEndian) { data.replaceSubrange(offset..<(offset + 4), with: $0) }
    }

    mutating func patchU32be(at offset: Int, _ v: UInt32) {
        withUnsafeBytes(of: v.bigEndian) { data.replaceSubrange(offset..<(offset + 4), with: $0) }
    }
}

/// Bounds-checked sequential reader over bytes (container parsers). Reads past the end return zeros
/// and set `overrun`, so parsers can check once instead of at every field.
struct ByteReader {
    let data: Data
    private(set) var offset: Int
    private(set) var overrun = false

    init(_ data: Data, offset: Int = 0) {
        self.data = data
        self.offset = offset
    }

    var remaining: Int { max(0, data.count - offset) }
    var isAtEnd: Bool { offset >= data.count }

    mutating func seek(_ o: Int) { offset = o }
    /// Moves forward; a length that is negative or past the end sets `overrun`.
    mutating func skip(_ n: Int) {
        guard n >= 0, n <= remaining else {
            overrun = true
            offset = data.count
            return
        }
        offset += n
    }

    mutating func bytes(_ n: Int) -> Data {
        guard n >= 0, n <= remaining else {
            overrun = true
            offset = data.count
            return Data()
        }
        let start = data.startIndex + offset
        offset += n
        return data.subdata(in: start..<(start + n))
    }

    mutating func u8() -> UInt8 {
        guard offset < data.count else {
            overrun = true
            return 0
        }
        defer { offset += 1 }
        return data[data.startIndex + offset]
    }

    private mutating func uint(_ n: Int, bigEndian: Bool) -> UInt64 {
        guard offset + n <= data.count else {
            overrun = true
            offset = data.count
            return 0
        }
        var v: UInt64 = 0
        let base = data.startIndex + offset
        for i in 0..<n {
            let b = UInt64(data[base + (bigEndian ? i : n - 1 - i)])
            v = (v << 8) | b
        }
        offset += n
        return v
    }

    mutating func u16le() -> UInt16 { UInt16(uint(2, bigEndian: false)) }
    mutating func u32le() -> UInt32 { UInt32(uint(4, bigEndian: false)) }
    mutating func u64le() -> UInt64 { uint(8, bigEndian: false) }
    mutating func u16be() -> UInt16 { UInt16(uint(2, bigEndian: true)) }
    mutating func u24be() -> UInt32 { UInt32(uint(3, bigEndian: true)) }
    mutating func u32be() -> UInt32 { UInt32(uint(4, bigEndian: true)) }
    mutating func u64be() -> UInt64 { uint(8, bigEndian: true) }
    mutating func i32le() -> Int32 { Int32(bitPattern: u32le()) }
    mutating func f32le() -> Float { Float(bitPattern: u32le()) }
    mutating func f64le() -> Double { Double(bitPattern: u64le()) }

    /// Four-character code decoded as Latin-1 (so A9 6E 61 6D reads as "©nam").
    mutating func fourCC() -> String { String(String.UnicodeScalarView(bytes(4).map { Unicode.Scalar($0) })) }

    /// Fixed-width text field, trimmed at the first NUL and of trailing spaces.
    mutating func fixedString(_ n: Int) -> String {
        Text.decodeCString(bytes(n))
    }
}

/// Text decoding helpers shared by the tag parsers.
enum Text {
    /// Bytes up to the first NUL, decoded as UTF-8 (falling back to Latin-1), trimmed.
    static func decodeCString(_ d: Data) -> String {
        let cut = d.firstIndex(of: 0).map { d[d.startIndex..<$0] } ?? d[...]
        let s = String(data: Data(cut), encoding: .utf8) ?? String(data: Data(cut), encoding: .isoLatin1) ?? ""
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func latin1(_ s: String) -> Data { s.data(using: .isoLatin1, allowLossyConversion: true) ?? Data() }
}

/// IEEE 754 80-bit extended float (AIFF sample rate).
enum Extended80 {
    static func encode(_ value: Double) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 10)
        guard value > 0 else { return out }
        let exponent = Int(floor(log2(value)))
        let mantissa = UInt64(value / pow(2, Double(exponent - 63)))
        let biased = UInt16(exponent + 16383)
        out[0] = UInt8(biased >> 8)
        out[1] = UInt8(biased & 0xFF)
        for i in 0..<8 { out[2 + i] = UInt8((mantissa >> UInt64(56 - 8 * i)) & 0xFF) }
        return out
    }

    static func decode(_ b: Data) -> Double {
        guard b.count >= 10 else { return 0 }
        let bytes = [UInt8](b.prefix(10))
        let exp = Int((UInt16(bytes[0] & 0x7F) << 8) | UInt16(bytes[1])) - 16383
        var mantissa: UInt64 = 0
        for i in 0..<8 { mantissa = (mantissa << 8) | UInt64(bytes[2 + i]) }
        let v = Double(mantissa) * pow(2, Double(exp - 63))
        return bytes[0] & 0x80 != 0 ? -v : v
    }
}
