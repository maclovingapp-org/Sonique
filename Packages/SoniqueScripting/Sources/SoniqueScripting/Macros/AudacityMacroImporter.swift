import Foundation

/// Imports Audacity macro `.txt` files (one command per line: `Name:Key="value" Key2="value"`).
///
/// Mapping is best effort: known commands and parameters are translated to Sonique command ids and
/// parameter ids (see `mappingTable`); parameters that do not translate are listed in the step's
/// note; unknown commands become **disabled** steps (`audacity.<Name>`) with a note, so nothing
/// in the original file is silently lost.
public enum AudacityMacroImporter {
    /// One `Key="value"` pair.
    public struct Parameter: Sendable, Hashable {
        public var name: String
        public var value: String
    }

    /// One parsed command line.
    public struct Line: Sendable, Hashable {
        public var lineNumber: Int
        public var command: String
        public var parameters: [Parameter]
    }

    /// Parses a macro file into command lines (blank lines and `#` / `;` comments are skipped).
    public static func parse(_ text: String) -> [Line] {
        var lines = [Line]()
        for (index, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix(";") else { continue }
            let command: String
            var rest = Substring("")
            if let colon = line.firstIndex(of: ":") {
                command = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                rest = line[line.index(after: colon)...]
            } else {
                command = line
            }
            lines.append(Line(lineNumber: index + 1, command: command, parameters: parseParameters(rest)))
        }
        return lines
    }

    /// Parses `Key="quoted \"value\"" Other=unquoted Spaced Key="x"`.
    public static func parseParameters(_ text: Substring) -> [Parameter] {
        var result = [Parameter]()
        var i = text.startIndex
        func skipSpaces() { while i < text.endIndex, text[i].isWhitespace { i = text.index(after: i) } }
        while true {
            skipSpaces()
            guard i < text.endIndex, let eq = text[i...].firstIndex(of: "=") else { break }
            let name = text[i..<eq].trimmingCharacters(in: .whitespaces)
            i = text.index(after: eq)
            var value = ""
            if i < text.endIndex, text[i] == "\"" {
                i = text.index(after: i)
                while i < text.endIndex, text[i] != "\"" {
                    if text[i] == "\\", text.index(after: i) < text.endIndex {
                        i = text.index(after: i)
                        switch text[i] {
                        case "n": value.append("\n")
                        case "t": value.append("\t")
                        default: value.append(text[i])
                        }
                    } else {
                        value.append(text[i])
                    }
                    i = text.index(after: i)
                }
                if i < text.endIndex { i = text.index(after: i) }
            } else {
                while i < text.endIndex, !text[i].isWhitespace {
                    value.append(text[i])
                    i = text.index(after: i)
                }
            }
            if !name.isEmpty { result.append(Parameter(name: name, value: value)) }
        }
        return result
    }

    /// Converts a whole macro file.
    public static func importMacro(_ text: String, name: String) -> Macro {
        let parsed = parse(text)
        return Macro(name: name, steps: parsed.flatMap(steps(for:)), comment: "Imported from an Audacity macro.")
    }

    /// Converts one command line to zero or more steps.
    public static func steps(for line: Line) -> [MacroStep] {
        let key = ParameterResolver.normalizedKey(line.command)
        guard let rule = AudacityCommandMap.byName[key] else {
            let reason = AudacityCommandMap.unsupported[key] ?? "Sonique has no equivalent of the Audacity command “\(line.command)”."
            var raw = [String: CommandValue]()
            for p in line.parameters { raw[p.name] = .string(p.value) }
            return [MacroStep(commandID: "audacity." + line.command, parameters: raw, enabled: false, note: "Line \(line.lineNumber): \(reason)")]
        }
        var byName = [String: String]()
        for p in line.parameters { byName[ParameterResolver.normalizedKey(p.name)] = p.value }
        var ignored = [String]()
        var params = rule.fixed
        let handled = Set(rule.params.keys).union(specialKeys(rule.special))
        for p in line.parameters {
            let k = ParameterResolver.normalizedKey(p.name)
            if let mapping = rule.params[k] {
                if let v = convert(p.value, mapping.conversion) { params[mapping.target] = v } else { ignored.append(p.name) }
            } else if k == "usepreset" {
                ignored.append("Use_Preset (“\(p.value)”): choose the preset in the step instead")
            } else if !handled.contains(k) {
                if rule.passThrough { params[lowerCamel(p.name)] = convert(p.value, .number) ?? .string(p.value) } else { ignored.append(p.name) }
            }
        }
        var steps = [MacroStep(commandID: rule.target, parameters: params)]
        applySpecial(rule.special, values: byName, steps: &steps)
        var notes = [String]()
        if let n = rule.note { notes.append(n) }
        if !ignored.isEmpty { notes.append("Ignored Audacity parameters: " + ignored.joined(separator: ", ") + ".") }
        if !notes.isEmpty { steps[0].note = "Line \(line.lineNumber): " + notes.joined(separator: " ") }
        return steps
    }

    /// Audacity command → Sonique command id, for the Script Reference and the Macro Manager help.
    public static var mappingTable: [(audacity: String, sonique: String)] {
        AudacityCommandMap.rules.flatMap { rule in rule.names.map { ($0, rule.target) } }
    }

    // MARK: Private

    private static func specialKeys(_ special: AudacitySpecial?) -> Set<String> {
        switch special {
        case .select: ["start", "end", "relativeto", "track", "trackcount", "mode"]
        case .silence: ["duration"]
        case .loudness: ["normalizeto", "lufslevel", "rmslevel"]
        case .curve, nil: []
        }
    }

    private static func applySpecial(_ special: AudacitySpecial?, values: [String: String], steps: inout [MacroStep]) {
        switch special {
        case .select:
            var p = [String: CommandValue]()
            if let s = values["start"].flatMap(Double.init) { p["start"] = .number(s) }
            if let e = values["end"].flatMap(Double.init) { p["end"] = .number(e) }
            if let r = values["relativeto"], let v = convert(r, AudacityCommandMap.relativeTo) { p["relativeTo"] = v }
            let hasTime = p["start"] != nil || p["end"] != nil
            var result = [MacroStep]()
            if hasTime { result.append(MacroStep(commandID: CoreCommandID.selectRange, parameters: p)) }
            if let t = values["track"].flatMap(Double.init) {
                var tp: [String: CommandValue] = ["trackIndex": .number(t), "mode": .string((values["mode"] ?? "set").lowercased())]
                if let c = values["trackcount"].flatMap(Double.init) { tp["trackCount"] = .number(c) }
                result.append(MacroStep(commandID: CoreCommandID.selectTracks, parameters: tp))
            }
            steps = result.isEmpty ? [MacroStep(commandID: CoreCommandID.selectAll)] : result
        case .silence:
            if let d = values["duration"].flatMap(Double.init) {
                steps = [MacroStep(commandID: CoreCommandID.silence, parameters: ["duration": .number(d)])]
            }
        case .loudness:
            let rms = values["normalizeto"].map { $0 == "1" || $0.lowercased().contains("rms") } ?? false
            steps[0].parameters["mode"] = .string(rms ? "rms" : "lufs")
            if let level = (rms ? values["rmslevel"] : values["lufslevel"]).flatMap(Double.init) { steps[0].parameters["target"] = .number(level) }
        case .curve:
            var points = [(Double, Double)]()
            var n = 0
            while let f = values["f\(n)"].flatMap(Double.init), let v = values["v\(n)"].flatMap(Double.init) {
                points.append((f, v))
                n += 1
            }
            if !points.isEmpty {
                steps[0].parameters["curve"] = .array(points.map { .object(["x": .number($0.0), "y": .number($0.1)]) })
            }
        case nil:
            break
        }
    }

    static func convert(_ raw: String, _ conversion: AudacityConversion) -> CommandValue? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        switch conversion {
        case .number: return Double(s).map(CommandValue.number)
        case .text: return .string(raw)
        case .bool: return CommandValue.string(s).boolValue.map(CommandValue.bool)
        case let .scale(k): return Double(s).map { .number($0 * k) }
        case .linearToDB:
            guard let r = Double(s), r > 0 else { return nil }
            return .number(20 * log10(r))
        case .percentToSemitones:
            guard let p = Double(s), p > -100 else { return nil }
            return .number(12 * log2(1 + p / 100))
        case .stripDBPrefix:
            let digits = s.lowercased().replacingOccurrences(of: "db", with: "")
            return Double(digits).map(CommandValue.number)
        case let .choice(map):
            return .string(map[ParameterResolver.normalizedKey(s)] ?? s.lowercased())
        }
    }

    private static func lowerCamel(_ name: String) -> String {
        let parts = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard let first = parts.first else { return name }
        let head = first.prefix(1).lowercased() + first.dropFirst()
        return head + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }
}
