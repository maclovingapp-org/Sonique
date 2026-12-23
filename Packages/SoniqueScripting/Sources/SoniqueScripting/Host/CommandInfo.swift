import Foundation

/// The value type a command parameter expects.
public enum CommandParameterType: String, Sendable, Hashable, Codable, CaseIterable {
    /// Any finite number (integers included).
    case number
    case string
    case bool
    /// One of `CommandParameterInfo.choices` (a string; an index is also accepted).
    case choice
    /// A time in seconds on the project timeline.
    case time
    /// A track identifier as reported by `projectInfo()`.
    case track
    /// A list of values (track id lists, curve points…).
    case array
    /// A nested set of named values (export metadata…).
    case object
}

/// Describes one parameter of a command, for the command palette, macro editor and script reference.
public struct CommandParameterInfo: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var type: CommandParameterType
    public var defaultValue: CommandValue?
    public var choices: [String]?
    public var help: String
    /// Inclusive numeric range, when the parameter has one.
    public var minimum: Double?
    public var maximum: Double?
    /// Display unit ("dB", "Hz", "s"…), when the parameter has one.
    public var unit: String?
    /// Optional parameters may be omitted; the command then uses `defaultValue` or its own behaviour.
    public var isOptional: Bool

    public init(
        id: String,
        name: String,
        type: CommandParameterType,
        defaultValue: CommandValue? = nil,
        choices: [String]? = nil,
        help: String = "",
        minimum: Double? = nil,
        maximum: Double? = nil,
        unit: String? = nil,
        isOptional: Bool = true
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.defaultValue = defaultValue
        self.choices = choices
        self.help = help
        self.minimum = minimum
        self.maximum = maximum
        self.unit = unit
        self.isOptional = isOptional
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        type = try c.decodeIfPresent(CommandParameterType.self, forKey: .type) ?? .string
        defaultValue = try c.decodeIfPresent(CommandValue.self, forKey: .defaultValue)
        choices = try c.decodeIfPresent([String].self, forKey: .choices)
        help = try c.decodeIfPresent(String.self, forKey: .help) ?? ""
        minimum = try c.decodeIfPresent(Double.self, forKey: .minimum)
        maximum = try c.decodeIfPresent(Double.self, forKey: .maximum)
        unit = try c.decodeIfPresent(String.self, forKey: .unit)
        isOptional = try c.decodeIfPresent(Bool.self, forKey: .isOptional) ?? true
    }

    /// The parameter as a script-visible object (`sonique.commands()` returns these).
    public var commandValue: CommandValue {
        var o: [String: CommandValue] = ["id": .string(id), "name": .string(name), "type": .string(type.rawValue), "help": .string(help), "optional": .bool(isOptional)]
        if let defaultValue { o["default"] = defaultValue }
        if let choices { o["choices"] = .array(choices.map(CommandValue.string)) }
        if let minimum { o["min"] = .number(minimum) }
        if let maximum { o["max"] = .number(maximum) }
        if let unit { o["unit"] = .string(unit) }
        return .object(o)
    }
}

/// Describes a command the host can execute: menu commands, effects (`effect.<id>`), macros (`macro.<id>`).
public struct CommandInfo: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var category: String
    public var help: String
    public var parameters: [CommandParameterInfo]

    public init(id: String, name: String, category: String, help: String = "", parameters: [CommandParameterInfo] = []) {
        self.id = id
        self.name = name
        self.category = category
        self.help = help
        self.parameters = parameters
    }

    /// Looks up a parameter by exact id.
    public func parameter(_ id: String) -> CommandParameterInfo? { parameters.first { $0.id == id } }

    /// The command as a script-visible object (`sonique.commands()` returns these).
    public var commandValue: CommandValue {
        .object([
            "id": .string(id),
            "name": .string(name),
            "category": .string(category),
            "help": .string(help),
            "parameters": .array(parameters.map(\.commandValue)),
        ])
    }
}
