import Foundation

/// A dynamically typed value passed to and returned from commands, macros and scripts.
///
/// It mirrors the JSON / JavaScript value model exactly, so parameters survive a round trip
/// through macro JSON files and the JavaScript bridge without loss. It encodes as plain JSON
/// (`1.5`, `"text"`, `true`, `[…]`, `{…}`, `null`), not as a tagged enum.
public enum CommandValue: Sendable, Hashable, Codable {
    case number(Double)
    case string(String)
    case bool(Bool)
    case array([CommandValue])
    case object([String: CommandValue])
    case null

    // MARK: Accessors

    /// The numeric value; booleans read as 0/1 and numeric strings are parsed.
    public var doubleValue: Double? {
        switch self {
        case let .number(v): v
        case let .bool(b): b ? 1 : 0
        case let .string(s): Double(s.trimmingCharacters(in: .whitespaces))
        default: nil
        }
    }

    /// The value rounded to an integer, when it is numeric.
    public var intValue: Int? {
        guard let d = doubleValue, d.isFinite else { return nil }
        return Int(d.rounded())
    }

    /// The string value; numbers and booleans are not converted.
    public var stringValue: String? {
        if case let .string(s) = self { return s }
        return nil
    }

    /// The boolean value; numbers are true when ≥ 0.5 and strings accept true/false/yes/no/1/0.
    public var boolValue: Bool? {
        switch self {
        case let .bool(b): return b
        case let .number(v): return v >= 0.5
        case let .string(s):
            switch s.lowercased() {
            case "true", "yes", "1", "on": return true
            case "false", "no", "0", "off": return false
            default: return nil
            }
        default: return nil
        }
    }

    public var arrayValue: [CommandValue]? {
        if case let .array(a) = self { return a }
        return nil
    }

    public var objectValue: [String: CommandValue]? {
        if case let .object(o) = self { return o }
        return nil
    }

    public var isNull: Bool { self == .null }

    /// Member lookup for `.object` values; `nil` for other kinds or missing keys.
    public subscript(key: String) -> CommandValue? { objectValue?[key] }

    /// Element lookup for `.array` values; `nil` when out of range.
    public subscript(index: Int) -> CommandValue? {
        guard let a = arrayValue, a.indices.contains(index) else { return nil }
        return a[index]
    }

    /// A short, JavaScript-like rendering used by the console and error messages.
    public var displayString: String {
        switch self {
        case let .number(v):
            if v.isFinite, v == v.rounded(), abs(v) < 1e15 { return String(Int64(v)) }
            return String(v)
        case let .string(s): return s
        case let .bool(b): return b ? "true" : "false"
        case .null: return "null"
        case let .array(a): return "[" + a.map(\.literal).joined(separator: ", ") + "]"
        case let .object(o):
            let body = o.keys.sorted().map { "\($0): \(o[$0].map(\.literal) ?? "null")" }
            return "{" + body.joined(separator: ", ") + "}"
        }
    }

    /// Like `displayString`, but strings are quoted (used inside arrays and objects).
    public var literal: String {
        if case let .string(s) = self { return "\"" + s.replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        return displayString
    }

    // MARK: Codable (plain JSON)

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let d = try? c.decode(Double.self) {
            self = .number(d)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([CommandValue].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode([String: CommandValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case let .number(v): try c.encode(v)
        case let .string(s): try c.encode(s)
        case let .bool(b): try c.encode(b)
        case let .array(a): try c.encode(a)
        case let .object(o): try c.encode(o)
        case .null: try c.encodeNil()
        }
    }
}

extension CommandValue: ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral, ExpressibleByStringLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral
{
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: CommandValue...) { self = .array(elements) }
    public init(nilLiteral: ()) { self = .null }
    public init(dictionaryLiteral elements: (String, CommandValue)...) {
        var o = [String: CommandValue]()
        for (k, v) in elements { o[k] = v }
        self = .object(o)
    }
}

extension CommandValue: CustomStringConvertible {
    public var description: String { displayString }
}

/// A command's named parameters.
public typealias CommandParameters = [String: CommandValue]
