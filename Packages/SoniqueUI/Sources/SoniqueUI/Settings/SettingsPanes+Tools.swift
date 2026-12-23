import AppKit
import SoniqueDSP
import SoniquePlugins
import SoniqueScripting
import SwiftUI

/// A long list of rows in one card, drawn lazily (Effects and Shortcuts have hundreds).
struct LazyCard<Item: Identifiable, Row: View>: View {
    let items: [Item]
    let row: (Item) -> Row

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                if i > 0 { Rectangle().fill(Noir.line).frame(height: 1).padding(.leading, 12) }
                row(item)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            }
        }
        .noirCard()
    }
}

// MARK: Effects and Plug-ins

struct EffectsPane: View {
    @Bindable var settings: AppSettings
    @State private var search = ""
    private var catalog: AudioUnitCatalog { PluginsService.shared.catalog }

    var body: some View {
        NoirSection("Menus", footer: "Turn off effects you never use to keep the Effects menu and the Effects list short.") {
            NoirPicker("Group effects", selection: $settings.prefs.effects.grouping) {
                ForEach(Preferences.Effects.Grouping.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }
        }
        NoirSearchField("Search effects and plug-ins", text: $search)
        let hits = EffectCategory.allCases.map { c in (c, EffectRegistry.descriptors(in: c).filter { matches($0.name) }) }.filter { !$0.1.isEmpty }
        if hits.isEmpty && !search.isEmpty {
            NoirNote(verbatim: "No built-in effect matches “\(search)”.")
        }
        ForEach(hits, id: \.0) { category, items in
            VStack(alignment: .leading, spacing: 6) {
                Text(LocalizedStringKey(category.rawValue)).noirCaption().padding(.leading, 4)
                LazyCard(items: items) { d in
                    Toggle(isOn: Binding(get: { !settings.prefs.effects.disabledEffects.contains(d.id) },
                                         set: { on in
                                             if on { settings.prefs.effects.disabledEffects.remove(d.id) } else { settings.prefs.effects.disabledEffects.insert(d.id) }
                                             AppController.shared.commandsRevision += 1
                                         })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.name).font(.body).foregroundStyle(Noir.ink)
                            Text(d.summary).font(Noir.detailFont).foregroundStyle(Noir.ink2).lineLimit(2)
                        }
                    }
                }
            }
        }
        NoirSection("Audio Units") {
            Toggle("Load Audio Unit effects installed on this Mac", isOn: $settings.prefs.effects.scanAudioUnits)
            Toggle("Look for new Audio Units when they are installed", isOn: Binding(
                get: { PluginsService.shared.catalog.preferences.rescanAutomatically },
                set: { PluginsService.shared.catalog.setRescanAutomatically($0) }))
            if settings.prefs.effects.scanAudioUnits {
                NoirRow(verbatim: "Found", detail: catalog.isScanning ? "Scanning" : "\(catalog.components.count) Audio Units") {
                    Button("Scan Again") { Task { await catalog.rescan() } }.buttonStyle(.noirCompact).disabled(catalog.isScanning)
                }
            }
        }
        if settings.prefs.effects.scanAudioUnits {
            let units = catalog.components.filter { matches($0.name) || matches($0.manufacturerName) }
            if !units.isEmpty {
                LazyCard(items: units) { c in
                    Toggle(isOn: Binding(get: { !catalog.preferences.disabled.contains(c.id) }, set: { catalog.setDisabled(c.id, !$0) })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.name).font(.body).foregroundStyle(Noir.ink)
                            Text("\(c.manufacturerName), version \(c.versionString)").font(Noir.detailFont).foregroundStyle(Noir.ink2)
                        }
                    }
                }
            }
        }
        EmptyView()
            .onAppear { if settings.prefs.effects.scanAudioUnits { PluginsService.shared.ensureScanned() } }
    }

    private func matches(_ s: String) -> Bool { search.isEmpty || s.localizedCaseInsensitiveContains(search) }
}

// MARK: Shortcuts

/// Shortcuts that two or more commands share, for the warning that stays visible until fixed.
@MainActor
enum ShortcutConflicts {
    static func find(_ prefs: Preferences.Shortcuts) -> [Shortcut: [SoniqueCommand]] {
        var map: [Shortcut: [SoniqueCommand]] = [:]
        for c in CommandRegistry.shared.ordered {
            if let s = CommandRegistry.shared.shortcut(for: c.id, prefs: prefs) { map[s, default: []].append(c) }
        }
        return map.filter { $0.value.count > 1 }
    }
}

struct ShortcutsPane: View {
    @Bindable var settings: AppSettings
    @State private var search = ""
    @State private var recording: CommandID?

    private var commands: [SoniqueCommand] {
        // Grouped by menu, with their Search titles; hidden aliases are not listed (C-36).
        let all = CommandRegistry.shared.visible.sorted { MainMenuBuilder.menuRank($0.category) < MainMenuBuilder.menuRank($1.category) }
        guard !search.isEmpty else { return all }
        return all.filter {
            $0.searchTitle.localizedCaseInsensitiveContains(search) || $0.category.localizedCaseInsensitiveContains(search)
                || (CommandRegistry.shared.shortcut(for: $0.id)?.displayString.localizedCaseInsensitiveContains(search) ?? false)
        }
    }

    var body: some View {
        let conflicts = ShortcutConflicts.find(settings.prefs.shortcuts)
        NoirSection("Starting set") {
            NoirPicker("Shortcut set", selection: $settings.prefs.shortcuts.keymap) {
                ForEach(Keymap.all, id: \.id) { Text($0.name).tag($0.id) }
            }
            .onChange(of: settings.prefs.shortcuts.keymap) { AppController.shared.commandsRevision += 1 }
            RestoreDefaultsRow(detail: settings.prefs.shortcuts.overrides.isEmpty ? "No shortcuts changed" : "\(settings.prefs.shortcuts.overrides.count) shortcuts changed") {
                settings.prefs.shortcuts.overrides = [:]
                AppController.shared.commandsRevision += 1
            }
        }
        if !conflicts.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Noir.warn)
                VStack(alignment: .leading, spacing: 2) {
                    Text(conflicts.count == 1 ? "One shortcut is used twice" : "\(conflicts.count) shortcuts are used twice").font(.body.weight(.semibold)).foregroundStyle(Noir.ink)
                    Text("Change one of the commands marked below so each key runs one command.").font(Noir.detailFont).foregroundStyle(Noir.ink2)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .noirCard()
            .accessibilityElement(children: .combine)
        }
        NoirSearchField("Search commands or keys", text: $search)
            .onChange(of: search) { _, _ in recording = nil }
        NoirNote("Click a shortcut, then press the new keys. Esc cancels.")
        if commands.isEmpty {
            NoirNote(verbatim: "No command matches “\(search)”.")
        } else {
            LazyCard(items: commands) { c in
                ShortcutRow(command: c, settings: settings, recording: $recording, conflictsWith: conflictNames(c, conflicts))
            }
        }
    }

    private func conflictNames(_ c: SoniqueCommand, _ conflicts: [Shortcut: [SoniqueCommand]]) -> [String] {
        guard let s = CommandRegistry.shared.shortcut(for: c.id, prefs: settings.prefs.shortcuts), let others = conflicts[s] else { return [] }
        return others.filter { $0.id != c.id }.map(\.title)
    }
}

private struct ShortcutRow: View {
    let command: SoniqueCommand
    @Bindable var settings: AppSettings
    @Binding var recording: CommandID?
    let conflictsWith: [String]
    @State private var monitor: Any?

    private var shortcut: Shortcut? { CommandRegistry.shared.shortcut(for: command.id, prefs: settings.prefs.shortcuts) }
    private var isRecording: Bool { recording == command.id }
    private var isChanged: Bool { settings.prefs.shortcuts.overrides[command.id.rawValue] != nil }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(command.searchTitle).font(.body).foregroundStyle(Noir.ink)
                if !conflictsWith.isEmpty {
                    Label("Also used by \(conflictsWith.joined(separator: ", "))", systemImage: "exclamationmark.triangle")
                        .font(Noir.detailFont).foregroundStyle(Noir.warn)
                } else {
                    Text(command.category).font(Noir.detailFont).foregroundStyle(Noir.ink2)
                }
            }
            Spacer(minLength: 8)
            Button { isRecording ? stop() : start() } label: {
                Text(isRecording ? "Press keys" : (shortcut?.displayString ?? "None"))
                    .font(isRecording ? Noir.detailFont : Noir.label(12))
                    .foregroundStyle(isRecording ? Noir.keyOnInk : (shortcut == nil ? Noir.ink2 : Noir.ink))
                    .frame(minWidth: 96, minHeight: Noir.heightSmall)
                    .padding(.horizontal, 8)
                    .background(Noir.keyShape.fill(isRecording ? AnyShapeStyle(Noir.keyOn) : AnyShapeStyle(Noir.key)))
                    .contentShape(Noir.keyShape)
            }
            .buttonStyle(.plain)
            .help(isRecording ? "Press the new shortcut, or Esc to cancel" : "Change the shortcut")
            .accessibilityLabel(Text("Shortcut for \(command.title)"))
            .accessibilityValue(Text(isRecording ? "Waiting for keys" : (shortcut?.displayString ?? "None")))
            Button {
                settings.prefs.shortcuts.overrides[command.id.rawValue] = isChanged ? nil : ""
                AppController.shared.commandsRevision += 1
            } label: {
                Image(systemName: isChanged ? "arrow.uturn.backward" : "xmark")
            }
            .buttonStyle(NoirTrayKeyStyle(width: 24, height: 24))
            .help(isChanged ? "Restore the default" : "Remove the shortcut")
            .accessibilityLabel(isChanged ? "Restore the default shortcut for \(command.title)" : "Remove the shortcut for \(command.title)")
            .disabled(!isChanged && shortcut == nil)
        }
        .onDisappear { stop() }
        .onChange(of: recording) { _, now in if now != command.id { removeMonitor() } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in if isRecording { stop() } }
    }

    private func start() {
        recording = command.id
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { event in
            // A click anywhere stops recording and goes on to what was clicked (A-28).
            if event.type != .keyDown { stop(); return event }
            if event.keyCode == 53 { stop(); return nil } // Esc cancels
            guard let s = Shortcut(event: event) else { return nil }
            // A shared key is allowed but stays flagged until one of the two changes.
            settings.prefs.shortcuts.overrides[command.id.rawValue] = s.storageString
            AppController.shared.commandsRevision += 1
            stop()
            return nil
        }
    }

    private func stop() {
        removeMonitor()
        if recording == command.id { recording = nil }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

// MARK: Automation

/// Macros and scripting.
struct AutomationPane: View {
    @Bindable private var prefs = ScriptingService.shared.preferences
    private var macros: [Macro] { SoniqueScriptHost.shared.macros?.macros ?? [] }

    var body: some View {
        NoirSection("Macros", footer: "Run a macro from Tools › Apply Macro, or on many files at once from the Macro Manager.") {
            NoirRow(verbatim: "Your macros", detail: macros.count == 1 ? "1 macro" : "\(macros.count) macros") {
                HStack(spacing: 6) {
                    Button("Macro Manager") {
                        if let doc = AppController.shared.currentDocument { doc.panels.show(.macros) }
                    }
                    .buttonStyle(.noirCompact)
                    .disabled(AppController.shared.currentDocument == nil)
                    .help(AppController.shared.currentDocument == nil ? "Open a project first" : "Show the Macro Manager")
                    Button("Show Folder") { NSWorkspace.shared.activateFileViewerSelecting([MacroLibrary.defaultDirectory]) }.buttonStyle(.noirCompact)
                }
            }
            Toggle("Stop at the first step that fails", isOn: $prefs.macroStopOnError)
        }
        NoirSection("Applying macros to files", footer: "{name} is the original file name, {macro} the macro, {index} the file's number.") {
            NoirPicker("Format", selection: $prefs.macroOutputFormat) {
                ForEach(ScriptingPreferences.outputFormats, id: \.self) { Text($0.uppercased()).tag($0) }
            }
            NoirRow("File names") { TextField("File names", text: $prefs.macroFileNameTemplate).frame(maxWidth: 200) }
            Toggle("Replace files that already exist", isOn: $prefs.macroOverwriteExisting)
        }
        NoirSection("Scripts", footer: "Scripts are JavaScript and control Sonique through the sonique object. They run on this Mac only.") {
            NoirPicker("Time limit", selection: $prefs.scriptTimeLimitSeconds) {
                Text("None").tag(0.0)
                Text("5 seconds").tag(5.0)
                Text("30 seconds").tag(30.0)
                Text("2 minutes").tag(120.0)
                Text("10 minutes").tag(600.0)
            }
            Toggle("Open the Script Console when a script runs", isOn: $prefs.showConsoleOnRun)
            Toggle("Clear the console before each run", isOn: $prefs.clearConsoleOnRun)
            Toggle("Allow Safari Web Inspector to debug scripts", isOn: $prefs.allowWebInspector)
            NoirRow("Reference") {
                Button("Scripting Reference") { AppController.shared.host?.showHelpDocument(.scripting) }.buttonStyle(.noirCompact)
            }
        }
        NoirSection {
            RestoreDefaultsRow(detail: "Macro and script settings") { prefs.resetToDefaults() }
        }
    }
}
