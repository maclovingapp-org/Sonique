import SoniqueScripting
import SwiftUI

/// Picks a command and fills its parameters.
struct AddMacroStepSheet: View {
    let add: (MacroStep) -> Void
    @State private var search = ""
    @State private var command: CommandInfo?
    @State private var values: [String: String] = [:]
    @Environment(\.dismiss) private var dismiss

    private var matches: [CommandInfo] {
        let all = SoniqueScriptHost.shared.commands
        return search.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NoirSheet("Add Step", systemImage: "list.bullet.rectangle", width: .large, primaryTitle: "Add",
                  primaryDisabledReason: disabledReason, primary: { addStep() }) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 14) { commandList.frame(width: 280); parametersForm.frame(minWidth: 320) }
                VStack(alignment: .leading, spacing: 14) { commandList; parametersForm }
            }
        }
    }

    /// A number setting with text that isn't a number is never dropped silently (S-32).
    var disabledReason: String? {
        guard let c = command else { return "Choose a command first." }
        for p in c.parameters where p.type == .number || p.type == .time {
            if let raw = values[p.id], Double(raw.trimmingCharacters(in: .whitespaces)) == nil { return "Enter a number for \(p.name)." }
        }
        return nil
    }

    private var commandList: some View {
        VStack(alignment: .leading, spacing: 8) {
            NoirSearchField("Search commands", text: $search)
            NoirList(matches.map(CommandRow.init), selection: Binding(get: { command?.id }, set: { id in
                command = matches.first { $0.id == id }
                values = [:]
            }), emptyMessage: "No command matches.") { row in
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.info.name).font(.body).foregroundStyle(Noir.ink)
                    Text(row.info.category).font(Noir.detailFont).foregroundStyle(Noir.ink2)
                }
            }
            .frame(height: 300)
            .noirTray(radius: Noir.radiusPanel)
        }
    }

    private var parametersForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let c = command {
                if !c.help.isEmpty { NoirNote(verbatim: c.help) }
                if c.parameters.isEmpty {
                    NoirNote("This command has no settings.")
                } else {
                    NoirSection("Settings") {
                        ForEach(c.parameters, id: \.id) { p in parameterRow(p) }
                    }
                }
            } else {
                NoirEmptyState("Choose a command to add it as a step.", systemImage: "list.bullet").frame(height: 200)
            }
        }
    }

    @ViewBuilder private func parameterRow(_ p: CommandParameterInfo) -> some View {
        let unit = p.unit.map { " (\($0))" } ?? ""
        if let choices = p.choices, !choices.isEmpty {
            NoirPicker(p.name, selection: Binding(get: { values[p.id] ?? p.defaultValue?.stringValue ?? choices[0] }, set: { values[p.id] = $0 })) {
                ForEach(choices, id: \.self) { Text($0).tag($0) }
            }
        } else if p.type == .bool {
            Toggle(p.name, isOn: Binding(get: { ["1", "true", "yes", "on"].contains((values[p.id] ?? p.defaultValue?.displayString ?? "").lowercased()) },
                                         set: { values[p.id] = $0 ? "true" : "false" }))
        } else {
            NoirRow(verbatim: p.name + unit) {
                TextField(p.name, text: Binding(get: { values[p.id] ?? p.defaultValue?.displayString ?? "" }, set: { values[p.id] = $0 }))
                    .frame(maxWidth: 180)
            }
        }
    }

    private func addStep() {
        guard let c = command else { return }
        var params = [String: CommandValue]()
        for p in c.parameters {
            guard let raw = values[p.id] else { continue }
            switch p.type {
            case .number, .time: if let d = Double(raw.trimmingCharacters(in: .whitespaces)) { params[p.id] = .number(d) }
            case .bool: params[p.id] = .bool(["1", "true", "yes", "on"].contains(raw.lowercased()))
            default: params[p.id] = .string(raw)
            }
        }
        add(MacroStep(commandID: c.id, parameters: params))
        dismiss()
    }
}

/// A command as a list row.
private struct CommandRow: Identifiable {
    let info: CommandInfo
    var id: String { info.id }
}
