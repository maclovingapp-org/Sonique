import AudioToolbox
import Foundation
import SoniqueCore

/// Which menu an Audio Unit belongs in. Instruments and MIDI processors are out of scope.
public enum AudioUnitKind: String, Codable, Sendable, CaseIterable {
    /// `kAudioUnitType_Effect` ('aufx').
    case effect
    /// `kAudioUnitType_MusicEffect` ('aumf') — hosted as a plain effect (no MIDI input).
    case musicEffect
    /// `kAudioUnitType_Generator` ('augn') — listed in the Generate menu.
    case generator

    /// The Core Audio component type code.
    public var componentType: UInt32 {
        switch self {
        case .effect: kAudioUnitType_Effect
        case .musicEffect: kAudioUnitType_MusicEffect
        case .generator: kAudioUnitType_Generator
        }
    }

    public init?(componentType: UInt32) {
        guard let kind = Self.allCases.first(where: { $0.componentType == componentType }) else { return nil }
        self = kind
    }

    /// Whether the unit consumes audio input (effects) or only produces it (generators).
    public var takesInput: Bool { self != .generator }
}

/// A scanned Audio Unit component, as listed in the effect browser.
public struct AudioUnitComponentInfo: Identifiable, Hashable, Sendable, Codable {
    public var id: AudioUnitComponentID
    public var kind: AudioUnitKind
    public var name: String
    public var manufacturerName: String
    /// Packed version (`0xMMMMmmbb`).
    public var version: UInt32
    public var versionString: String
    public var hasCustomView: Bool
    /// System and user tags ("Delay", "Filter", …).
    public var tags: [String]
    /// Implemented with the v3 (app extension) API.
    public var isV3: Bool
    /// Declares itself safe to open inside a sandboxed process.
    public var isSandboxSafe: Bool
    /// Last `auval` result known to the system.
    public var passesValidation: Bool
    /// Localized component type ("Effect", "Generator").
    public var typeName: String

    public init(id: AudioUnitComponentID, kind: AudioUnitKind, name: String, manufacturerName: String, version: UInt32 = 0, versionString: String = "", hasCustomView: Bool = false, tags: [String] = [], isV3: Bool = false, isSandboxSafe: Bool = true, passesValidation: Bool = true, typeName: String = "") {
        self.id = id
        self.kind = kind
        self.name = name
        self.manufacturerName = manufacturerName
        self.version = version
        self.versionString = versionString
        self.hasCustomView = hasCustomView
        self.tags = tags
        self.isV3 = isV3
        self.isSandboxSafe = isSandboxSafe
        self.passesValidation = passesValidation
        self.typeName = typeName
    }

    /// Whether a sandboxed Sonique can open it (sandbox-safe v2 units and every v3 extension).
    public var canLoadInSandbox: Bool { isSandboxSafe || isV3 }

    /// "Apple: AUDelay".
    public var displayName: String { "\(manufacturerName): \(name)" }

    /// A project reference to this component with no saved state.
    public var reference: AudioUnitReference {
        AudioUnitReference(type: id.type, subtype: id.subtype, manufacturer: id.manufacturer, name: name, manufacturerName: manufacturerName)
    }

    /// Case- and diacritic-insensitive match against name, manufacturer, tags and the four-char codes.
    public func matches(_ query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return true }
        let haystack = ([name, manufacturerName, typeName, id.rawValue] + tags).joined(separator: " ")
        return terms.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}
