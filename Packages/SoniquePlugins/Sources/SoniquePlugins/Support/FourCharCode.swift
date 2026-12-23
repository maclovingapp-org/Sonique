import AudioToolbox
import Foundation
import SoniqueCore

/// Four-character-code helpers for Audio Unit component identifiers ('aufx', 'dely', 'appl').
public enum FourCharCode {
    /// Packs up to four ASCII characters big-endian (`"aufx"` → 0x61756678). Shorter strings are space-padded.
    public static func make(_ string: String) -> UInt32 {
        var bytes = Array(string.utf8.prefix(4))
        while bytes.count < 4 { bytes.append(0x20) }
        return bytes.reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// The printable form of a code; non-printable bytes are rendered as `?`.
    public static func string(_ code: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
        return String(decoding: bytes.map { (0x20...0x7E).contains($0) ? $0 : 0x3F }, as: UTF8.self)
    }
}

extension AudioComponentDescription {
    /// A description matching exactly one component (flags zero).
    init(type: UInt32, subtype: UInt32, manufacturer: UInt32) {
        self.init(componentType: type, componentSubType: subtype, componentManufacturer: manufacturer, componentFlags: 0, componentFlagsMask: 0)
    }

    /// `"aufx.dely.appl"`.
    var identifierString: String {
        AudioUnitComponentID(type: componentType, subtype: componentSubType, manufacturer: componentManufacturer).rawValue
    }
}

/// Stable identity of an Audio Unit component: type, subtype and manufacturer codes.
///
/// The string form (`"aufx.dely.appl"`) is what favorites/disabled lists persist.
public struct AudioUnitComponentID: Hashable, Codable, Sendable, CustomStringConvertible, Comparable {
    public var type: UInt32
    public var subtype: UInt32
    public var manufacturer: UInt32

    public init(type: UInt32, subtype: UInt32, manufacturer: UInt32) {
        self.type = type
        self.subtype = subtype
        self.manufacturer = manufacturer
    }

    /// Builds an ID from four-character strings: `AudioUnitComponentID("aufx", "dely", "appl")`.
    public init(_ type: String, _ subtype: String, _ manufacturer: String) {
        self.init(type: FourCharCode.make(type), subtype: FourCharCode.make(subtype), manufacturer: FourCharCode.make(manufacturer))
    }

    /// The component referenced by a project effect.
    public init(_ reference: AudioUnitReference) {
        self.init(type: reference.type, subtype: reference.subtype, manufacturer: reference.manufacturer)
    }

    /// Parses `"aufx.dely.appl"`; nil when malformed.
    public init?(rawValue: String) {
        let parts = rawValue.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ $0.utf8.count == 4 }) else { return nil }
        self.init(String(parts[0]), String(parts[1]), String(parts[2]))
    }

    public var rawValue: String {
        "\(FourCharCode.string(type)).\(FourCharCode.string(subtype)).\(FourCharCode.string(manufacturer))"
    }

    public var description: String { rawValue }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var componentDescription: AudioComponentDescription {
        AudioComponentDescription(type: type, subtype: subtype, manufacturer: manufacturer)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        let raw = try c.decode(String.self)
        guard let id = AudioUnitComponentID(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Malformed Audio Unit component ID \(raw)")
        }
        self = id
    }
}
