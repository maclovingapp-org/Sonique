import SoniqueScripting
import SwiftUI

/// Sonique Script console: an editor, a transcript and a line that evaluates JavaScript, with history.
/// Side by side when the dock is wide, stacked when narrow.
struct ScriptConsolePanel: View {
    @Bindable var model: DocumentModel
    @Bindable var service = ScriptingService.shared
    @State private var line = ""
    @FocusState private var lineFocused: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                editor.frame(minWidth: 300)
                Rectangle().fill(Noir.line).frame(width: 1)
                transcript.frame(minWidth: 260)
            }
            VStack(spacing: 0) {
                editor.frame(minHeight: 120)
                Rectangle().fill(Noir.line).frame(height: 1)
                transcript.frame(minHeight: 120)
            }
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { toolbar }
                HStack(spacing: 6) { toolbar(compact: true) }
            }
            .padding(8)
            TextEditor(text: $service.editorSource)
                .font(Noir.code(12))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous).fill(Noir.card))
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
                .accessibilityLabel("Script editor")
                // ⌘↩ runs the script only while typing in it, not wherever focus is (P-48).
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.command), !service.runtime.isRunning else { return .ignored }
                    service.run(source: service.editorSource, name: "Script")
                    return .handled
                }
        }
    }

    @ViewBuilder private var toolbar: some View { toolbar(compact: false) }

    @ViewBuilder private func toolbar(compact: Bool) -> some View {
        Menu {
            ForEach(ExampleScripts.all) { ex in Button(ex.name) { service.editorSource = ex.source } }
        } label: { compact ? AnyView(Image(systemName: "doc.text")) : AnyView(Label("Examples", systemImage: "doc.text")) }
            .menuStyle(.button).buttonStyle(.noirCompact).menuIndicator(.hidden).fixedSize()
            .help("Load an example script").accessibilityLabel("Examples")
        Button { open() } label: { compact ? AnyView(Image(systemName: "folder")) : AnyView(Label("Open", systemImage: "folder")) }
            .buttonStyle(.noirCompact).help("Open a script into the editor").accessibilityLabel("Open script")
        Button { save() } label: { compact ? AnyView(Image(systemName: "square.and.arrow.down")) : AnyView(Label("Save", systemImage: "square.and.arrow.down")) }
            .buttonStyle(.noirCompact).help("Save the script").accessibilityLabel("Save script")
        Spacer(minLength: 4)
        if service.runtime.isRunning {
            Button { service.stop() } label: { Label("Stop", systemImage: "stop.fill") }.buttonStyle(.noirCompact)
        }
        Button { service.run(source: service.editorSource, name: "Script") } label: { Label("Run", systemImage: "play.fill") }
            .buttonStyle(NoirKeyStyle(.prominent, size: .small))
            .disabled(service.runtime.isRunning)
            .help("Run the script (⌘↩ in the editor)")
    }

    private var transcript: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        if service.console.entries.isEmpty {
                            Text("Results and messages appear here.").font(Noir.detailFont).foregroundStyle(Noir.ink2)
                        }
                        ForEach(service.console.entries) { e in
                            Text(e.text)
                                .font(Noir.code(11))
                                .foregroundStyle(color(e.kind))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(e.id)
                        }
                    }
                    .padding(10)
                }
                .onChange(of: service.console.entries.count) { _, _ in
                    if let last = service.console.entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            Rectangle().fill(Noir.line).frame(height: 1)
            HStack(spacing: 6) {
                Text("›").font(Noir.code(13)).foregroundStyle(Noir.ink)
                TextField("Evaluate JavaScript", text: $line)
                    .textFieldStyle(.plain)
                    .font(Noir.code(12))
                    .focused($lineFocused)
                    .onSubmit(evaluate)
                    .onKeyPress(.upArrow) { if let h = service.console.previousHistory() { line = h }; return .handled }
                    .onKeyPress(.downArrow) { line = service.console.nextHistory() ?? ""; return .handled }
                Button { service.console.clear() } label: { Image(systemName: "trash") }
                    .buttonStyle(NoirTrayKeyStyle(width: 24, height: 24)).help("Clear the console").accessibilityLabel("Clear the console")
                Button { AppController.shared.run("help.scripting") } label: { Image(systemName: "book") }
                    .buttonStyle(NoirTrayKeyStyle(width: 24, height: 24)).help("Script reference").accessibilityLabel("Script reference")
            }
            .padding(8)
        }
    }

    private func evaluate() {
        let text = line
        guard !text.isEmpty else { return }
        line = ""
        service.console.draft = text
        Task { await service.console.submit(using: service.runtime) }
    }

    private func color(_ k: ConsoleEntry.Kind) -> Color {
        switch k {
        case .error: Noir.warn
        case .warn: Noir.warn
        case .input, .result, .log: Noir.ink
        case .system, .info: Noir.ink2
        }
    }

    private func open() {
        do { try service.openScriptFile() } catch { model.present(error) }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Script.sonique.js"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var doc = ScriptDocument(name: url.deletingPathExtension().lastPathComponent, source: service.editorSource)
        do { _ = try doc.save(to: url) } catch { model.present(error) }
    }
}
