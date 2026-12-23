import AppKit
import SoniqueScripting
import UniformTypeIdentifiers

/// Owns the shared script runtime + console and runs macros/scripts for the app.
@MainActor
@Observable
public final class ScriptingService {
    public static let shared = ScriptingService()
    public let console = ScriptConsole()
    public private(set) var runtime: ScriptRuntime
    public var editorSource = "// Sonique Script: ⌘↩ runs it\nconst p = sonique.project();\nconsole.log(`${p.name}: ${p.tracks.length} tracks, ${p.duration.toFixed(1)} s`);\n"
    public var macroRunner: MacroRunner
    public var lastMacroReport: MacroRunReport?
    /// Settings ▸ Scripting and Settings ▸ Macros.
    public let preferences = ScriptingPreferences()
    private let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"

    init() {
        let host = SoniqueScriptHost.shared
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        runtime = ScriptRuntime(host: host, console: console, options: ScriptRuntime.Options(timeLimit: nil, appVersion: version))
        macroRunner = MacroRunner(host: host)
        host.logSink = { [weak self] msg in self?.console.append(.info, msg) }
        MacroMenu.populate = { [weak self] menu in self?.populateMacroMenu(menu) }
        registerMacroCommands()
    }

    /// Registers `macro.<id>` commands (palette, shortcuts, menus).
    public func registerMacroCommands() {
        for m in SoniqueScriptHost.shared.macros?.macros ?? [] {
            let id = CoreCommandID.macro(m.id)
            CommandRegistry.shared.register(SoniqueCommand(CommandID(id), m.name, category: "Tools ▸ Apply Macro", image: "list.bullet.rectangle", help: m.comment ?? "") { [weak self] ctx in
                self?.runMacro(m, document: ctx.document)
            })
        }
    }

    func populateMacroMenu(_ menu: NSMenu) {
        let macros = SoniqueScriptHost.shared.macros?.macros ?? []
        if macros.isEmpty {
            let item = NSMenuItem(title: "No Macros", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        for m in macros {
            menu.addItem(ClosureMenuItem(m.name) { [weak self] in self?.runMacro(m, document: AppController.shared.currentDocument) })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Apply Macro to Files…") { AppController.shared.currentDocument?.panels.show(.macros) })
    }

    public func runMacro(_ macro: Macro, document: DocumentModel?) {
        SoniqueScriptHost.shared.pinnedDocument = document
        Task { @MainActor in
            let report = await macroRunner.run(macro, options: preferences.runOptions)
            lastMacroReport = report
            if let doc = document ?? AppController.shared.currentDocument {
                if report.succeeded {
                    doc.toast("Macro “\(macro.name)” finished.", style: .success)
                } else if let f = report.failures.first {
                    // The step's name, not its command ID (P-47).
                    let title = SoniqueScriptHost.shared.commands.first { $0.id == f.commandID }?.name ?? CommandRegistry.title(CommandID(f.commandID))
                    doc.toast("Macro “\(macro.name)” stopped at step \(f.index + 1), \(title).", style: .error)
                }
            }
            SoniqueScriptHost.shared.pinnedDocument = nil
        }
    }

    public func run(source: String, name: String) {
        runtime.options = preferences.runtimeOptions(appVersion: appVersion)
        if preferences.clearConsoleOnRun { console.clear() }
        if preferences.showConsoleOnRun { AppController.shared.currentDocument?.panels.show(.scriptConsole) }
        console.append(.system, "Running \(name)…")
        Task { @MainActor in
            do {
                let result = try await runtime.run(source, name: name)
                if result != .null { console.append(.result, result.displayString) }
                if let d = runtime.lastDuration { console.append(.system, "Finished in \(d.formatted(.units(allowed: [.seconds, .milliseconds])))") }
            } catch {
                console.append(.error, error.localizedDescription)
            }
        }
    }

    public func stop() { runtime.stop() }

    /// Tools ▸ Run Script File…
    /// Loads a script file into the console's editor without running it.
    public func openScriptFile() throws {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "js") ?? .javaScript, .javaScript]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        editorSource = try ScriptDocument.load(from: url).source
    }

    public func runScriptFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "js") ?? .javaScript, .javaScript]
        guard panel.runModal() == .OK, let url = panel.url, let doc = try? ScriptDocument.load(from: url) else { return }
        editorSource = doc.source
        run(source: doc.source, name: doc.name)
    }
}

extension DocumentModel {
    public func runScriptFromPanel() {
        panels.show(.scriptConsole)
        ScriptingService.shared.runScriptFile()
    }
}
