import SoniqueScripting
import SwiftUI
import UniformTypeIdentifiers

/// Macro Manager (3.7 feature, restored): macros, their steps, run and batch-apply.
struct MacrosPanel: View {
    @Bindable var model: DocumentModel
    @State private var renaming = false
    @State private var addingStep = false
    @State private var batchFormat = ScriptingService.shared.preferences.macroOutputFormat
    @State private var error: String?

    private var library: MacroLibrary? { SoniqueScriptHost.shared.macros }
    /// Kept on the document so it survives switching tabs (P-43).
    private var selectedID: UUID? {
        get { model.panelState.selectedMacroID }
        nonmutating set { model.panelState.selectedMacroID = newValue }
    }
    private var selected: Macro? { selectedID.flatMap { library?.macro(id: $0) } ?? library?.macros.first }

    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if renaming, let m = selected {
                    // Renamed in place, not in an app-modal alert (P-47).
                    CommitTextField(label: "Macro name", text: m.name, autofocus: true, onEnd: { renaming = false }) { v in attempt { try library?.rename(id: m.id, to: v) } }
                        .frame(maxWidth: 200)
                } else {
                    NoirPopup("Macro", selection: Binding(get: { selected?.id }, set: { selectedID = $0 }), maxWidth: 180) {
                        ForEach(library?.macros ?? []) { m in Text(m.name).tag(Optional(m.id)) }
                    }
                }
                Spacer(minLength: 4)
                NoirMoreMenu("Macro options") {
                    Button("New Macro") { attempt { selectedID = try library?.create().id } }
                    Button("Duplicate") { attempt { if let id = selected?.id { selectedID = try library?.duplicate(id: id).id } } }.disabled(selected == nil)
                    Button("Rename…") { rename() }.disabled(selected == nil)
                    NoirMenuSeparator()
                    Button("Import…") { importMacro() }
                    Button("Export…") { exportMacro() }.disabled(selected == nil)
                    NoirMenuSeparator()
                    Button("Delete…", role: .destructive) { confirmDelete = true }.disabled(selected == nil)
                }
            }
            .padding(.horizontal, PanelHeader.padding)
            .padding(.vertical, 8)
            if let m = selected {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if m.steps.isEmpty {
                            NoirEmptyState("This macro has no steps yet.", systemImage: "list.bullet") {
                                Button("Add Step") { addingStep = true }.buttonStyle(.noir)
                            }
                            .frame(minHeight: 140)
                        }
                        ForEach(Array(m.steps.enumerated()), id: \.element.id) { i, step in
                            NoirListRow {
                                HStack(alignment: .top, spacing: 8) {
                                    NoirCheckbox("", isOn: Binding(get: { step.enabled }, set: { v in var s = step; s.enabled = v; attempt { try library?.updateStep(s, in: m.id) } }))
                                        .accessibilityLabel("Run step \(i + 1)")
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(i + 1). \(title(step.commandID))").font(.body.weight(.medium)).foregroundStyle(step.enabled ? Noir.ink : Noir.ink2)
                                        if !step.parameters.isEmpty {
                                            Text(step.parameters.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.displayString)" }.joined(separator: "  "))
                                                .font(Noir.label(10.5)).foregroundStyle(Noir.ink2).lineLimit(2)
                                        }
                                        if let note = step.note {
                                            Label(note, systemImage: "exclamationmark.triangle").font(Noir.detailFont).foregroundStyle(Noir.warn)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    // A visible ⋯ per step, not a hidden context menu (P-47).
                                    NoirMoreMenu("More for step \(i + 1)") { stepMenu(m, i) }
                                }
                            }
                            .contextMenu { stepMenu(m, i) }
                        }
                    }
                    .padding(6)
                }
                Rectangle().fill(Noir.line).frame(height: 1)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { footer(m) }
                    VStack(alignment: .leading, spacing: 8) { footer(m) }
                }
                .padding(PanelHeader.padding)
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").font(Noir.detailFont).foregroundStyle(Noir.warn)
                        .padding(.horizontal, 10).padding(.bottom, 8)
                }
            } else {
                NoirEmptyState("A macro runs a list of commands and effects in one go.", systemImage: "list.bullet.rectangle") {
                    Button("New Macro") { attempt { selectedID = try library?.create().id } }.buttonStyle(.noir)
                }
            }
        }
        .sheet(isPresented: $addingStep) {
            if let m = selected {
                AddMacroStepSheet { step in attempt { try library?.insertStep(step, in: m.id) } }
                    .environment(\.noirSheetMaxHeight, max((NSApp.keyWindow?.frame.height ?? 760) - 120, 320))
                    .presentationBackground(Noir.sheet)
            }
        }
        .confirmationDialog("Delete “\(selected?.name ?? "")”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { attempt { if let id = selected?.id { try library?.delete(id: id); selectedID = nil } } }
        } message: {
            Text("The macro and its steps are deleted. This cannot be undone.")
        }
    }

    @ViewBuilder private func stepMenu(_ m: Macro, _ i: Int) -> some View {
        Button("Move Up") { attempt { try library?.moveSteps(in: m.id, fromOffsets: IndexSet(integer: i), toOffset: i - 1) } }.disabled(i == 0)
        Button("Move Down") { attempt { try library?.moveSteps(in: m.id, fromOffsets: IndexSet(integer: i), toOffset: i + 2) } }.disabled(i == m.steps.count - 1)
        NoirMenuSeparator()
        Button("Remove Step", role: .destructive) { attempt { try library?.removeSteps(in: m.id, atOffsets: IndexSet(integer: i)) } }
    }

    /// Runs only after a confirmation (P-47).
    private func runOnProject(_ m: Macro) {
        let ok = model.confirm(UserConfirmation(title: "Run “\(m.name)” on this project?", message: "Its \(m.steps.filter(\.enabled).count) steps run one after another. You can undo the changes.", action: "Run Macro"))
        if ok { ScriptingService.shared.runMacro(m, document: model) }
    }

    @ViewBuilder private func footer(_ m: Macro) -> some View {
        Button { addingStep = true } label: { Label("Add Step", systemImage: "plus") }.buttonStyle(.noirCompact)
        Spacer(minLength: 0)
        if ScriptingService.shared.macroRunner.isRunning {
            NoirProgressRing(fraction: ScriptingService.shared.macroRunner.progress.fraction)
            Button("Stop") { ScriptingService.shared.macroRunner.cancel() }.buttonStyle(.noirCompact)
        } else {
            Menu {
                Picker("Format", selection: $batchFormat) { ForEach(["wav", "flac", "mp3", "m4a", "ogg", "opus"], id: \.self) { Text($0.uppercased()).tag($0) } }
                Button("Choose Files…") { applyToFiles(m) }
            } label: { Label("Apply to Files", systemImage: "doc.on.doc") }
                .menuStyle(.button).buttonStyle(.noirCompact).menuIndicator(.hidden).fixedSize()
            Button { runOnProject(m) } label: { Label("Run on Project", systemImage: "play.fill") }
                .buttonStyle(NoirKeyStyle(.prominent, size: .small))
                .disabled(m.steps.isEmpty)
        }
    }

    private func title(_ id: String) -> String {
        SoniqueScriptHost.shared.commands.first { $0.id == id }?.name ?? id
    }

    private func attempt(_ body: () throws -> Void) {
        do {
            try body()
            error = nil
            ScriptingService.shared.registerMacroCommands()
        } catch let e { error = e.localizedDescription }
    }

    private func rename() { renaming = true }

    private func importMacro() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt { selectedID = try library?.importMacro(from: url).id }
    }

    private func exportMacro() {
        guard let m = selected else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(m.name).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt { try library?.exportMacro(id: m.id, to: url) }
    }

    private func applyToFiles(_ m: Macro) {
        let open = NSOpenPanel()
        open.allowsMultipleSelection = true
        open.allowedContentTypes = [.audio]
        open.message = String(localized: "Choose audio files to process.")
        guard open.runModal() == .OK, !open.urls.isEmpty else { return }
        let files = open.urls
        let out = NSOpenPanel()
        out.canChooseDirectories = true
        out.canChooseFiles = false
        out.canCreateDirectories = true
        out.message = String(localized: "Choose where to save the processed files.")
        guard out.runModal() == .OK, let folder = out.url else { return }
        let format = batchFormat
        Task { @MainActor in
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() } }
            let report = await ScriptingService.shared.macroRunner.apply(m, toFiles: files, options: { var o = ScriptingService.shared.preferences.batchOptions(outputFolder: folder); o.format = format; return o }())
            let ok = report.files.filter(\.succeeded).count
            model.toast("Processed \(ok) of \(files.count) files.", style: ok == files.count ? .success : .warning)
            if ok > 0 { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
        }
    }
}
