import Foundation
import SoniqueDSP

/// Bridges `EffectRegistry` descriptors to commands, so every effect, generator and analyzer is
/// scriptable as `effect.<descriptor id>` without the scripting layer hard-coding the list.
public enum EffectCommands {
    /// Command descriptions for descriptors (default: the whole registry).
    public static func commands(from descriptors: [EffectDescriptor] = EffectRegistry.all) -> [CommandInfo] {
        descriptors.map(command(for:))
    }

    /// The command describing one effect.
    public static func command(for descriptor: EffectDescriptor) -> CommandInfo {
        CommandInfo(
            id: CoreCommandID.effect(descriptor.id),
            name: descriptor.name,
            category: descriptor.category.rawValue,
            help: descriptor.summary,
            parameters: descriptor.params.map(parameter(for:))
        )
    }

    /// The command parameter describing one `ParamSpec`.
    public static func parameter(for spec: ParamSpec) -> CommandParameterInfo {
        let help = spec.help.isEmpty ? spec.name : spec.help
        switch spec.kind {
        case let .number(lo, hi, d, unit, _, _):
            return CommandParameterInfo(id: spec.id, name: spec.name, type: .number, defaultValue: .number(d), help: help,
                                        minimum: lo, maximum: hi, unit: unit.symbol.isEmpty ? nil : unit.symbol)
        case let .integer(lo, hi, d, unit):
            return CommandParameterInfo(id: spec.id, name: spec.name, type: .number, defaultValue: .number(Double(d)), help: help,
                                        minimum: Double(lo), maximum: Double(hi), unit: unit.symbol.isEmpty ? nil : unit.symbol)
        case let .choice(options, d):
            let def: CommandValue? = options.indices.contains(d) ? .string(options[d]) : nil
            return CommandParameterInfo(id: spec.id, name: spec.name, type: .choice, defaultValue: def, choices: options, help: help)
        case let .toggle(d):
            return CommandParameterInfo(id: spec.id, name: spec.name, type: .bool, defaultValue: .bool(d), help: help)
        case let .text(d):
            return CommandParameterInfo(id: spec.id, name: spec.name, type: .string, defaultValue: .string(d), help: help)
        case let .curve(points):
            return CommandParameterInfo(id: spec.id, name: spec.name, type: .array, defaultValue: curveValue(points), help: help)
        }
    }

    /// Converts command parameters to `EffectParameters` for `descriptor`: choices accept names or
    /// indices, toggles accept booleans, curves accept `[{x, y}]` or `[[x, y]]`; missing values take
    /// their defaults and numbers are clamped. Unknown keys are ignored.
    public static func effectParameters(_ values: [String: CommandValue], for descriptor: EffectDescriptor) throws -> EffectParameters {
        let commandID = CoreCommandID.effect(descriptor.id)
        let resolved = ParameterResolver.resolve(values, for: command(for: descriptor))
        var result = EffectParameters()
        for spec in descriptor.params {
            guard let value = resolved[spec.id], !value.isNull else { continue }
            result[spec.id] = try paramValue(value, spec: spec, commandID: commandID)
        }
        return result.normalized(for: descriptor.params)
    }

    static func paramValue(_ value: CommandValue, spec: ParamSpec, commandID: String) throws -> ParamValue {
        func invalid(_ reason: String) -> ScriptHostError {
            .invalidParameter(command: commandID, parameter: spec.id, reason: reason)
        }
        switch spec.kind {
        case .number, .integer:
            guard let d = value.doubleValue, d.isFinite else { throw invalid("expected a number, got \(value.literal)") }
            return .number(d)
        case let .choice(options, _):
            if let s = value.stringValue, Double(s) == nil {
                guard let i = options.firstIndex(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) ?? options.firstIndex(where: {
                    ParameterResolver.normalizedKey($0) == ParameterResolver.normalizedKey(s)
                }) else {
                    throw invalid("expected one of \(options.joined(separator: ", "))")
                }
                return .number(Double(i))
            }
            guard let d = value.doubleValue else { throw invalid("expected a choice name or index") }
            return .number(d)
        case .toggle:
            guard let b = value.boolValue else { throw invalid("expected true or false") }
            return .number(b ? 1 : 0)
        case .text:
            return .text(value.stringValue ?? value.displayString)
        case .curve:
            guard let items = value.arrayValue else { throw invalid("expected an array of {x, y} points") }
            var points = [CurvePoint]()
            for item in items {
                if let x = item["x"]?.doubleValue, let y = item["y"]?.doubleValue {
                    points.append(CurvePoint(x: x, y: y))
                } else if let x = item[0]?.doubleValue, let y = item[1]?.doubleValue {
                    points.append(CurvePoint(x: x, y: y))
                } else {
                    throw invalid("curve points must be {x, y} or [x, y]")
                }
            }
            return .curve(points)
        }
    }

    static func curveValue(_ points: [CurvePoint]) -> CommandValue {
        .array(points.map { .object(["x": .number($0.x), "y": .number($0.y)]) })
    }
}
