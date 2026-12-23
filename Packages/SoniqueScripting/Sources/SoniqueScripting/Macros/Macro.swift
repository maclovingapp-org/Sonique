import Foundation

/// One command in a macro.
public struct MacroStep: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var commandID: String
    public var parameters: [String: CommandValue]
    public var enabled: Bool
    /// Free-form annotation (the Audacity importer explains unmapped lines here).
    public var note: String?

    public init(id: UUID = UUID(), commandID: String, parameters: [String: CommandValue] = [:], enabled: Bool = true, note: String? = nil) {
        self.id = id
        self.commandID = commandID
        self.parameters = parameters
        self.enabled = enabled
        self.note = note
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        commandID = try c.decode(String.self, forKey: .commandID)
        parameters = try c.decodeIfPresent([String: CommandValue].self, forKey: .parameters) ?? [:]
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }
}

/// A named sequence of commands (Audacity's Macro Manager, restored).
///
/// Stored as one JSON file per macro in `MacroLibrary.directory`:
/// ```json
/// { "format": 1, "id": "…", "name": "Fade Ends", "shortcut": "⌥⌘F",
///   "steps": [ { "commandID": "select.range", "parameters": { "start": 0, "end": 1 }, "enabled": true } ] }
/// ```
public struct Macro: Sendable, Hashable, Codable, Identifiable {
    /// Current file format version.
    public static let formatVersion = 1
    /// File extension of exported macros.
    public static let fileExtension = "json"

    public var id: UUID
    public var name: String
    public var steps: [MacroStep]
    /// Keyboard shortcut in the app's shortcut notation (e.g. "⌥⌘1"); opaque to this package.
    public var shortcut: String?
    /// Optional description shown in the Macro Manager.
    public var comment: String?

    public init(id: UUID = UUID(), name: String, steps: [MacroStep] = [], shortcut: String? = nil, comment: String? = nil) {
        self.id = id
        self.name = name
        self.steps = steps
        self.shortcut = shortcut
        self.comment = comment
    }

    private enum CodingKeys: String, CodingKey { case format, id, name, steps, shortcut, comment }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let format = try c.decodeIfPresent(Int.self, forKey: .format) ?? Macro.formatVersion
        guard format <= Macro.formatVersion else {
            throw DecodingError.dataCorruptedError(forKey: .format, in: c, debugDescription: "Macro format \(format) is newer than this version of Sonique supports.")
        }
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        steps = try c.decodeIfPresent([MacroStep].self, forKey: .steps) ?? []
        shortcut = try c.decodeIfPresent(String.self, forKey: .shortcut)
        comment = try c.decodeIfPresent(String.self, forKey: .comment)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Macro.formatVersion, forKey: .format)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(steps, forKey: .steps)
        try c.encodeIfPresent(shortcut, forKey: .shortcut)
        try c.encodeIfPresent(comment, forKey: .comment)
    }

    /// Pretty-printed, key-sorted JSON (stable diffs for users who keep macros in git).
    public func jsonData() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(self)
    }

    /// Decodes a macro from JSON data.
    public static func decode(_ data: Data) throws -> Macro {
        try JSONDecoder().decode(Macro.self, from: data)
    }

    /// The `macro.<uuid>` command id under which the app may register this macro.
    public var commandID: String { CoreCommandID.macro(id) }

    /// Whether this is one of `BuiltInMacros` (by id).
    public var isBuiltIn: Bool { BuiltInMacros.ids.contains(id) }
}
