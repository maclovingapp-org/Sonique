import Foundation

/// An attribute value from Audacity's binary XML.
enum AudacityValue: Equatable {
    case string(String)
    case int(Int64)
    case bool(Bool)
    case double(Double)

    var double: Double? {
        switch self {
        case let .double(d): d.isFinite ? d : nil
        case let .int(i): Double(i)
        case let .bool(b): b ? 1 : 0
        case let .string(s): Double(s).flatMap { $0.isFinite ? $0 : nil }
        }
    }

    var int: Int64? {
        switch self {
        case let .int(i): i
        case let .double(d): Int64(exactly: d.rounded(.towardZero))
        case let .bool(b): b ? 1 : 0
        case let .string(s): Int64(s)
        }
    }

    var string: String {
        switch self {
        case let .string(s): s
        case let .int(i): String(i)
        case let .bool(b): b ? "1" : "0"
        case let .double(d): String(d)
        }
    }
}

/// A decoded element of an Audacity project document.
final class AudacityElement {
    let name: String
    var attributes: [(String, AudacityValue)] = []
    var children: [AudacityElement] = []

    init(_ name: String) { self.name = name }

    subscript(_ key: String) -> AudacityValue? { attributes.first { $0.0 == key }?.1 }
    func double(_ key: String) -> Double? { self[key]?.double }
    func int(_ key: String) -> Int64? { self[key]?.int }
    func string(_ key: String) -> String? { self[key]?.string }
    func bool(_ key: String) -> Bool { (self[key]?.int ?? 0) != 0 }
    func all(_ child: String) -> [AudacityElement] { children.filter { $0.name == child } }
    func first(_ child: String) -> AudacityElement? { children.first { $0.name == child } }
}

/// Audacity 3.x `ProjectSerializer` binary XML: the `dict` blob (character size + name table) followed
/// by the `doc` blob (tags/attributes referring to 2-byte name IDs). Little-endian; strings are in the
/// writer's `wxStringCharType` (UTF-32 on macOS/Linux, UTF-16 on Windows, as declared by FT_CharSize).
enum AudacityBinaryXML {
    enum FieldType: UInt8 {
        case charSize = 0, startTag, endTag, string, int, bool, long, longLong, sizeT, float, double, data, raw, push, pop, name
    }

    enum DecodeError: Error, Equatable { case truncated, unknownName(UInt16), unknownField(UInt8), noRoot, tooDeep }

    static func decode(dict: Data, doc: Data) throws -> AudacityElement {
        var r = ByteReader(dict + doc)
        var names: [UInt16: String] = [:]
        var nameStack: [[UInt16: String]] = []
        var charSize = 1
        var stack: [AudacityElement] = []
        var root: AudacityElement?

        func text(_ n: Int) -> String {
            let d = r.bytes(n)
            switch charSize {
            case 2: return String(data: d, encoding: .utf16LittleEndian) ?? ""
            case 4: return String(data: d, encoding: .utf32LittleEndian) ?? ""
            default: return String(decoding: d, as: UTF8.self)
            }
        }
        func lookup(_ id: UInt16) throws -> String {
            guard let n = names[id] else { throw DecodeError.unknownName(id) }
            return n
        }
        func setAttr(_ id: UInt16, _ v: AudacityValue) throws {
            let key = try lookup(id)
            stack.last?.attributes.append((key, v))
        }

        while !r.isAtEnd {
            let byte = r.u8()
            guard let type = FieldType(rawValue: byte) else { throw DecodeError.unknownField(byte) }
            switch type {
            case .charSize: charSize = Int(r.u8())
            case .push:
                nameStack.append(names)
                names = [:]
            case .pop: names = nameStack.popLast() ?? names
            case .name:
                let id = r.u16le()
                let len = Int(r.u16le())
                names[id] = text(len)
            case .startTag:
                let e = AudacityElement(try lookup(r.u16le()))
                // Audacity nests under 10 levels; freeing a tree thousands deep would exhaust the stack.
                guard stack.count < 256 else { throw DecodeError.tooDeep }
                if let parent = stack.last { parent.children.append(e) } else if root == nil { root = e }
                stack.append(e)
            case .endTag:
                _ = r.u16le()
                _ = stack.popLast()
            case .string:
                let id = r.u16le()
                let len = Int(r.i32le())
                try setAttr(id, .string(text(len)))
            case .int:
                let id = r.u16le()
                try setAttr(id, .int(Int64(r.i32le())))
            case .bool:
                let id = r.u16le()
                try setAttr(id, .bool(r.u8() != 0))
            case .long:
                let id = r.u16le()
                try setAttr(id, .int(Int64(r.i32le())))
            case .longLong:
                let id = r.u16le()
                try setAttr(id, .int(Int64(bitPattern: r.u64le())))
            case .sizeT:
                let id = r.u16le()
                try setAttr(id, .int(Int64(r.u32le())))
            case .float:
                let id = r.u16le()
                let v = r.f32le()
                _ = r.i32le()
                try setAttr(id, .double(Double(v)))
            case .double:
                let id = r.u16le()
                let v = r.f64le()
                _ = r.i32le()
                try setAttr(id, .double(v))
            case .data, .raw:
                r.skip(Int(r.i32le()))
            }
            if r.overrun { throw DecodeError.truncated }
        }
        guard let root else { throw DecodeError.noRoot }
        return root
    }

    /// Writes the same format (UTF-32 strings, like Audacity on macOS). Used for fixtures and interchange.
    struct Encoder {
        private(set) var dict = ByteWriter()
        private(set) var doc = ByteWriter()
        private var ids: [String: UInt16] = [:]

        init() {
            dict.u8(FieldType.charSize.rawValue)
            dict.u8(4)
        }

        private mutating func id(_ name: String) -> UInt16 {
            if let i = ids[name] { return i }
            let i = UInt16(ids.count)
            ids[name] = i
            let bytes = utf32(name)
            dict.u8(FieldType.name.rawValue)
            dict.u16le(i)
            dict.u16le(UInt16(bytes.count))
            dict.bytes(bytes)
            return i
        }

        private func utf32(_ s: String) -> Data { s.data(using: .utf32LittleEndian) ?? Data() }

        mutating func header() {
            let text = utf32("<?xml version=\"1.0\" standalone=\"no\" ?>\n")
            doc.u8(FieldType.raw.rawValue)
            doc.i32le(Int32(text.count))
            doc.bytes(text)
        }

        mutating func start(_ name: String) {
            let i = id(name)
            doc.u8(FieldType.startTag.rawValue)
            doc.u16le(i)
        }

        mutating func end(_ name: String) {
            let i = id(name)
            doc.u8(FieldType.endTag.rawValue)
            doc.u16le(i)
        }

        mutating func attr(_ name: String, _ value: String) {
            let i = id(name)
            let bytes = utf32(value)
            doc.u8(FieldType.string.rawValue)
            doc.u16le(i)
            doc.i32le(Int32(bytes.count))
            doc.bytes(bytes)
        }

        mutating func attr(_ name: String, int value: Int32) {
            let i = id(name)
            doc.u8(FieldType.int.rawValue)
            doc.u16le(i)
            doc.i32le(value)
        }

        mutating func attr(_ name: String, bool value: Bool) {
            let i = id(name)
            doc.u8(FieldType.bool.rawValue)
            doc.u16le(i)
            doc.u8(value ? 1 : 0)
        }

        mutating func attr(_ name: String, long value: Int32) {
            let i = id(name)
            doc.u8(FieldType.long.rawValue)
            doc.u16le(i)
            doc.i32le(value)
        }

        mutating func attr(_ name: String, longLong value: Int64) {
            let i = id(name)
            doc.u8(FieldType.longLong.rawValue)
            doc.u16le(i)
            doc.u64le(UInt64(bitPattern: value))
        }

        mutating func attr(_ name: String, sizeT value: UInt32) {
            let i = id(name)
            doc.u8(FieldType.sizeT.rawValue)
            doc.u16le(i)
            doc.u32le(value)
        }

        mutating func attr(_ name: String, double value: Double, digits: Int32 = 8) {
            let i = id(name)
            doc.u8(FieldType.double.rawValue)
            doc.u16le(i)
            doc.f64le(value)
            doc.i32le(digits)
        }

        mutating func attr(_ name: String, float value: Float, digits: Int32 = 8) {
            let i = id(name)
            doc.u8(FieldType.float.rawValue)
            doc.u16le(i)
            doc.f32le(value)
            doc.i32le(digits)
        }
    }
}
