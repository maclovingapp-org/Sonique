import Foundation

/// Matches loosely written parameter names and values to a command's declared parameters.
///
/// Scripts, macro files and imported Audacity macros may spell parameter ids differently from the
/// registry (`PeakLevel`, `peak_level`, "Peak Level"). Keys are matched exactly first, then by id or
/// display name ignoring case, spaces and punctuation. Values are coerced to the declared type
/// (numeric strings → numbers, 0/1/"true" → booleans, choice indices → choice names). Keys that
/// match nothing are passed through unchanged so the host can decide.
public enum ParameterResolver {
    /// Lowercased ASCII letters and digits only: `Peak_Level` → `peaklevel`.
    public static func normalizedKey(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Returns `parameters` with keys renamed to declared ids and values coerced to declared types.
    public static func resolve(_ parameters: [String: CommandValue], for command: CommandInfo?) -> [String: CommandValue] {
        guard let command, !command.parameters.isEmpty else { return parameters }
        var byKey = [String: CommandParameterInfo]()
        for p in command.parameters {
            byKey[normalizedKey(p.name)] = byKey[normalizedKey(p.name)] ?? p
        }
        for p in command.parameters { byKey[normalizedKey(p.id)] = p }

        var result = [String: CommandValue]()
        // Exact ids first so they win over fuzzy matches of other keys.
        for (key, value) in parameters where command.parameter(key) != nil {
            if let info = command.parameter(key) { result[key] = coerce(value, to: info) }
        }
        for (key, value) in parameters where command.parameter(key) == nil {
            if let info = byKey[normalizedKey(key)] {
                if result[info.id] == nil { result[info.id] = coerce(value, to: info) }
            } else {
                result[key] = value
            }
        }
        return result
    }

    /// Converts `value` to the declared type of `info` when a lossless interpretation exists.
    public static func coerce(_ value: CommandValue, to info: CommandParameterInfo) -> CommandValue {
        switch info.type {
        case .number, .time:
            if case .string = value, let d = value.doubleValue { return .number(d) }
            if case let .bool(b) = value { return .number(b ? 1 : 0) }
            return value
        case .bool:
            if case .bool = value { return value }
            return value.boolValue.map(CommandValue.bool) ?? value
        case .choice:
            guard let choices = info.choices, !choices.isEmpty else { return value }
            if case let .number(d) = value, d == d.rounded(), let i = Int(exactly: d), choices.indices.contains(i) {
                return .string(choices[i])
            }
            if let s = value.stringValue {
                if let exact = choices.first(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) { return .string(exact) }
                let n = normalizedKey(s)
                if let fuzzy = choices.first(where: { normalizedKey($0) == n }) { return .string(fuzzy) }
            }
            return value
        case .string:
            switch value {
            case .number, .bool: return .string(value.displayString)
            default: return value
            }
        case .track:
            if case .number = value { return .string(value.displayString) }
            return value
        case .array, .object:
            return value
        }
    }
}
