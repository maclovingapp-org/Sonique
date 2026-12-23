import AppKit
import SoniqueAudio
import SoniqueIO
import SoniqueScripting
import SwiftUI

/// Which help document is showing.
@MainActor
@Observable
public final class HelpNavigation {
    public var selection: HelpDocument
    /// A How To topic to scroll to.
    public var topic: String?
    public init(_ document: HelpDocument = .welcome) { selection = document }
}

/// The Help window: a sidebar of documents with a search field, the document at the right.
public struct HelpDocumentView: View {
    @Bindable var navigation: HelpNavigation
    @State private var search = ""
    @FocusState private var listFocused: Bool

    public init(document: HelpDocument) { navigation = HelpNavigation(document) }
    public init(navigation: HelpNavigation) { self.navigation = navigation }

    private var documents: [HelpDocument] { HelpDocument.matching(search) }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 220)
            Rectangle().fill(Noir.line).frame(width: 1)
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(navigation.selection)
        }
        .frame(minWidth: 640, minHeight: 440)
        .noirScreen()
        .noirWindowBackground()
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            NoirSearchField("Search help", text: $search)
                .padding(.top, 40)
                .padding(.horizontal, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(documents) { d in
                        HelpSidebarRow(document: d, selected: navigation.selection == d) { navigation.selection = d }
                        // Matching How To topics are listed under it and jump straight to the answer.
                        if d == .howTo && !search.trimmingCharacters(in: .whitespaces).isEmpty {
                            ForEach(HowTo.matching(search).prefix(6)) { topic in
                                Button { navigation.selection = .howTo; navigation.topic = topic.id } label: {
                                    Text(topic.title).font(Noir.detailFont).foregroundStyle(Noir.ink2).lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 38).padding(.vertical, 2)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    if documents.isEmpty {
                        Text("Nothing in Help matches “\(search)”.").font(Noir.detailFont).foregroundStyle(Noir.ink2).padding(10)
                    }
                }
                .padding(.horizontal, 10)
            }
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { move(1); return .handled }
            .onKeyPress(.upArrow) { move(-1); return .handled }
            .onAppear { listFocused = true }
        }
        .background(Noir.body)
        .onChange(of: search) { _, _ in
            if let first = documents.first, !documents.contains(navigation.selection) { navigation.selection = first }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Help documents")
    }

    private func move(_ d: Int) {
        let list = documents
        guard !list.isEmpty else { return }
        let i = list.firstIndex(of: navigation.selection) ?? 0
        navigation.selection = list[min(max(i + d, 0), list.count - 1)]
    }

    @ViewBuilder private var page: some View {
        switch navigation.selection {
        case .welcome: WelcomeHelp()
        case .howTo: HowToHelp(navigation: navigation)
        case .quickStart: QuickStartHelp()
        case .shortcuts: ShortcutsHelp()
        case .permissions: PermissionsHelp()
        case .formats: FormatsHelp()
        case .scripting: ScriptingHelp()
        case .releaseNotes: ReleaseNotesHelp()
        case .acknowledgements: AcknowledgementsHelp()
        }
    }
}

private struct HelpSidebarRow: View {
    let document: HelpDocument
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: document.systemImage).frame(width: 20).foregroundStyle(selected ? Noir.ink : Noir.ink2).accessibilityHidden(true)
                Text(document.sidebarTitle).font(.body).foregroundStyle(Noir.ink).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .padding(.horizontal, 10)
            .background(Noir.keyShape.fill(selected ? Noir.keyRaised : (hover ? Noir.key : Color.clear)))
            .contentShape(Noir.keyShape)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Page layout shared by the help documents.
struct HelpPage<Content: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(Noir.pageTitleFont).foregroundStyle(Noir.ink).accessibilityAddTraits(.isHeader)
                    if let subtitle { Text(subtitle).font(.body).foregroundStyle(Noir.ink2).fixedSize(horizontal: false, vertical: true) }
                }
                content
            }
            .padding(.horizontal, 28)
            .padding(.top, 38)
            .padding(.bottom, 28)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A topic: SF Symbol, heading and text.
struct HelpTopic: View {
    let systemImage: String
    let title: LocalizedStringKey
    let text: Text

    init(systemImage: String, title: LocalizedStringKey, text: LocalizedStringKey) {
        self.systemImage = systemImage
        self.title = title
        self.text = Text(text)
    }

    init(systemImage: String, title: LocalizedStringKey, verbatim: String) {
        self.systemImage = systemImage
        self.title = title
        text = Text(verbatim: verbatim)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Noir.ink)
                .frame(width: 32, height: 32)
                .background(Noir.trayShape.fill(Noir.key))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(Noir.ink)
                text.font(.body).foregroundStyle(Noir.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// "⇧⌘E" for a command, or the menu path when it has no shortcut.
@MainActor
func helpKey(_ id: CommandID, or fallback: String) -> String {
    ConsoleShortcuts.display(id) ?? fallback
}

// MARK: Basics

struct WelcomeHelp: View {
    struct Topic { let icon: String; let title: String; let text: String }

    /// The basics of the window, in the rebuilt interface's words.
    @MainActor static var topics: [Topic] {
        [
            Topic(icon: "rectangle.stack", title: "Projects and tracks",
                  text: "A project holds audio tracks and marker tracks. Each audio track holds clips you can move, trim, split and fade. Edits never change your original files, and every step can be undone (\(helpKey("edit.undo", or: "Edit › Undo")))."),
            Topic(icon: "rectangle.bottomthird.inset.filled", title: "The console",
                  text: "At the bottom: the display (what is playing and what is selected), the edit keys SPLIT, DELETE, TRIM, FADE IN, FADE OUT and EFFECTS, then PLAY, RECORD, LOOP and MASTER. The status line under the keys says what happened and how to undo it."),
            Topic(icon: "record.circle", title: "Recording",
                  text: "Press RECORD (\(helpKey("transport.record", or: "Playback › Record"))). The display says where it records; Audio Setup at the top right chooses the microphone and shows its level."),
            Topic(icon: "slider.horizontal.3", title: "Effects",
                  text: "Select audio and press EFFECTS. Choose an effect, Preview it, then Apply to change the audio, or keep it adjustable in Track Effects."),
            Topic(icon: "flag", title: "Markers",
                  text: "Add Marker (\(helpKey("edit.addLabelAtPlayback", or: "Edit › Add Marker"))) marks a moment or, over a selection, a stretch. Use markers to find your way, as chapters, or to split an export into several files."),
            Topic(icon: "square.and.arrow.up", title: "Exporting",
                  text: "EXPORT at the top right (\(helpKey("file.exportAudio", or: "File › Export Audio"))) makes an audio file. Save keeps an editable Sonique project instead."),
            Topic(icon: "magnifyingglass", title: "Find any command",
                  text: "The search key at the top right (\(helpKey("tools.commandPalette", or: "Edit › Search"))) finds every command by name, without knowing its menu."),
        ]
    }

    var body: some View {
        HelpPage("Sonique Basics", subtitle: "Record, edit, repair and mix audio, then export it in the format you need.") {
            ForEach(Array(Self.topics.enumerated()), id: \.offset) { _, t in
                HelpTopic(systemImage: t.icon, title: LocalizedStringKey(t.title), verbatim: t.text)
            }
            HStack(spacing: 10) {
                Button("Open the Demo Project") { QuickStart.openDemo(host: AppController.shared.host) }
                    .buttonStyle(.noirProminent)
                Button("How To") { AppController.shared.host?.showHelpDocument(.howTo) }
                    .buttonStyle(.noir)
            }
        }
    }
}

// MARK: How To

/// Task topics (A-12): "Record a voice", "Remove a mistake", "Add music under a voice", "Export an episode"…
struct HowToHelp: View {
    @Bindable var navigation: HelpNavigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            HelpPage("How To", subtitle: "Short answers for everyday jobs, with the names of the keys to press.") {
                ForEach(HowTo.topics) { topic in
                    HelpTopic(systemImage: topic.systemImage, title: LocalizedStringKey(topic.title), verbatim: topic.text)
                        .id(topic.id)
                }
            }
            .onAppear { if let t = navigation.topic { proxy.scrollTo(t, anchor: .top) } }
            .onChange(of: navigation.topic) { _, t in if let t { withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(t, anchor: .top) } } }
        }
    }
}

// MARK: Quick Start

struct QuickStartHelp: View {
    var body: some View {
        HelpPage("Quick Start", subtitle: "Five steps through the demo project, with a voice, music and chapters.") {
            ForEach(Array(QuickStartCoach.steps.enumerated()), id: \.offset) { i, step in
                HelpTopic(systemImage: step.icon, title: LocalizedStringKey("\(i + 1). \(step.title)"), verbatim: step.body)
            }
            HStack(spacing: 10) {
                Button("Open the Demo Project") { QuickStart.openDemo(host: AppController.shared.host) }
                    .buttonStyle(.noirProminent)
                Text("The demo audio is made by Sonique, so you can change it freely.").font(Noir.detailFont).foregroundStyle(Noir.ink2)
            }
        }
    }
}

// MARK: Keyboard Shortcuts

struct ShortcutsHelp: View {
    @State private var search = ""

    private var groups: [(String, [(String, String)])] {
        let reg = CommandRegistry.shared
        var byCategory: [String: [(String, String)]] = [:]
        var order: [String] = []
        for c in reg.visible.sorted(by: { MainMenuBuilder.menuRank($0.category) < MainMenuBuilder.menuRank($1.category) }) {
            guard let s = reg.shortcut(for: c.id) else { continue }
            if !search.isEmpty, !(c.searchTitle.localizedCaseInsensitiveContains(search) || s.displayString.localizedCaseInsensitiveContains(search)) { continue }
            let group = c.category.components(separatedBy: " ▸ ").first ?? c.category
            if byCategory[group] == nil { order.append(group) }
            byCategory[group, default: []].append((c.searchTitle, s.displayString))
        }
        return order.map { ($0, byCategory[$0] ?? []) }
    }

    var body: some View {
        HelpPage("Keyboard Shortcuts", subtitle: "The shortcuts in use now. Change them in Settings › Shortcuts.") {
            HStack(spacing: 10) {
                NoirSearchField("Search shortcuts", text: $search).frame(maxWidth: 280)
                Button("Change Shortcuts") { AppController.shared.host?.showSettings(pane: .shortcuts) }.buttonStyle(.noirCompact)
            }
            ForEach(groups, id: \.0) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(LocalizedStringKey(group.0)).noirCaption().padding(.leading, 4)
                    LazyVStack(spacing: 0) {
                        ForEach(Array(group.1.enumerated()), id: \.offset) { i, row in
                            if i > 0 { Rectangle().fill(Noir.line).frame(height: 1).padding(.leading, 12) }
                            HStack(spacing: 12) {
                                Text(row.0).font(.body).foregroundStyle(Noir.ink)
                                Spacer(minLength: 8)
                                Text(row.1).font(Noir.label(12)).foregroundStyle(Noir.ink)
                            }
                            .padding(.horizontal, 12)
                            .frame(minHeight: 32)
                        }
                    }
                    .noirCard()
                }
            }
            if groups.isEmpty {
                NoirNote(verbatim: "No shortcut matches “\(search)”.")
            }
        }
    }
}

// MARK: Permissions and Security

struct PermissionsHelp: View {
    var body: some View {
        HelpPage("Permissions and Security", subtitle: "What Sonique can reach, and why.") {
            HelpTopic(systemImage: "mic", title: "Microphone",
                      text: "Used only while you record or monitor an input. Sonique asks the first time you record. Settings › Audio shows whether it is allowed and opens the right System Settings pane.")
            Button("Open Audio Settings") { AppController.shared.host?.showSettings(pane: .audioSetup) }.buttonStyle(.noirCompact).padding(.leading, 46)
            HelpTopic(systemImage: "folder", title: "Files",
                      text: "Sonique runs in the macOS App Sandbox. It can open and save only the files and folders you choose, plus its own working files.")
            HelpTopic(systemImage: "puzzlepiece.extension", title: "Audio Units",
                      text: "Audio Unit plug-ins run inside the sandbox too. If a plug-in crashes, Sonique bypasses it and your project stays open.")
            HelpTopic(systemImage: "network", title: "Network",
                      text: "Sonique connects only to macloving.app to check for updates, which are verified with Sonique's signing key before they install. There are no accounts, analytics or tracking.")
            HelpTopic(systemImage: "chevron.left.forwardslash.chevron.right", title: "Scripts and macros",
                      text: "Scripts run inside Sonique with no access to the network or to files you haven't chosen. You can set a time limit in Settings › Automation.")
        }
    }
}

// MARK: Formats

struct FormatsHelp: View {
    static let formats: [(String, String)] = [
        ("WAV, RF64, Wave64", "Uncompressed and floating point, any length"),
        ("AIFF, AIFC, CAF", "Uncompressed, Apple Lossless and other Core Audio codecs"),
        ("FLAC", "Lossless, with tags"),
        ("MP3", "With ID3 tags and chapters"),
        ("AAC, ALAC (M4A, MP4)", "Including the audio of video files"),
        ("Ogg Vorbis, Opus", "With Vorbis comments"),
        ("AMR, AC-3", "Through Core Audio"),
    ]

    var body: some View {
        HelpPage("Formats Sonique Opens", subtitle: "Drop any of these on Sonique, or choose File › Import.") {
            NoirSection("Audio files") {
                ForEach(Self.formats, id: \.0) { f in
                    NoirRow(verbatim: f.0, detail: f.1) { EmptyView() }
                }
            }
            NoirSection("Other sources") {
                ImportAction(title: "Audacity projects (.aup3)", detail: "Tracks, clips, envelopes and markers.", command: "file.importAudacity")
                ImportAction(title: "Raw data", detail: "Headerless audio: you choose the encoding, byte order, channels and rate.", command: "file.importRaw")
                ImportAction(title: "Markers", detail: "Audacity marker text files.", command: "file.importLabels")
                ImportAction(title: "Sample data", detail: "Text files with one sample value per line.", command: "file.importSampleData")
            }
        }
    }
}

private struct ImportAction: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let command: String

    var body: some View {
        let hasProject = AppController.shared.currentDocument != nil
        NoirRow(title, detail: detail) {
            Button("Import") { _ = AppController.shared.run(CommandID(command)) }
                .buttonStyle(.noirCompact)
                .disabled(!hasProject)
                .help(hasProject ? "Import into the current project" : "Open a project first")
        }
    }
}

// MARK: Scripting Reference

struct ScriptingHelp: View {
    @State private var search = ""
    private let reference = ScriptReference.standard

    var body: some View {
        HelpPage(LocalizedStringKey(reference.title), subtitle: LocalizedStringKey(reference.introduction)) {
            NoirSearchField("Search the reference", text: $search).frame(maxWidth: 320)
            if search.isEmpty {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(reference.sections) { section in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(section.title).font(Noir.sheetTitleFont).foregroundStyle(Noir.ink)
                            Text(section.overview).font(.body).foregroundStyle(Noir.ink2).fixedSize(horizontal: false, vertical: true)
                            ForEach(section.entries) { ReferenceEntryView(entry: $0) }
                            ForEach(Array(section.tables.enumerated()), id: \.offset) { _, table in ReferenceTableView(table: table) }
                        }
                    }
                }
            } else {
                let hits = reference.search(search)
                ForEach(Array(hits.enumerated()), id: \.offset) { _, hit in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(hit.section.title).noirCaption()
                        ReferenceEntryView(entry: hit.entry)
                    }
                }
                if hits.isEmpty { NoirNote(verbatim: "Nothing in the reference matches “\(search)”.") }
            }
        }
    }
}

private struct ReferenceEntryView: View {
    let entry: ScriptReference.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.signature).font(Noir.code(12, .semibold)).foregroundStyle(Noir.ink).textSelection(.enabled)
            Text(entry.summary).font(.body).foregroundStyle(Noir.ink).fixedSize(horizontal: false, vertical: true)
            ForEach(entry.parameters, id: \.name) { p in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(p.name).font(Noir.code(11)).foregroundStyle(Noir.ink)
                    Text(p.description).font(Noir.detailFont).foregroundStyle(Noir.ink2)
                }
                .padding(.leading, 12)
            }
            if let r = entry.returns {
                Text("Returns \(r)").font(Noir.detailFont).foregroundStyle(Noir.ink2).padding(.leading, 12)
            }
            if let example = entry.example {
                ScrollView(.horizontal) {
                    Text(example)
                        .font(Noir.code(11.5))
                        .foregroundStyle(Noir.ink)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous).fill(Noir.tray))
            }
        }
        .padding(.vertical, 4)
    }
}

private struct ReferenceTableView: View {
    let table: ScriptReference.Table

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow { ForEach(table.headers, id: \.self) { Text($0).noirCaption(10.5, color: Noir.ink) } }
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { i, cell in
                            Text(cell).font(i == 0 ? Noir.code(11.5) : Noir.detailFont).foregroundStyle(i == 0 ? Noir.ink : Noir.ink2).textSelection(.enabled)
                        }
                    }
                }
            }
            .padding(12)
        }
        .noirCard()
    }
}

// MARK: Release Notes

/// One version's notes from CHANGELOG.md.
struct ReleaseNote: Equatable, Sendable {
    var version: String
    var date: String?
    var lines: [String]
}

enum ReleaseNotes {
    /// Parses "## 1.0.1 — 2026-11-14" headings and "- " lines.
    static func parse(_ text: String) -> [ReleaseNote] {
        var out: [ReleaseNote] = []
        var skipping = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                let head = line.dropFirst(3)
                // A heading with a note in brackets ("(not released…)") was never released: skip it (A-26).
                if head.contains("(") { skipping = true; continue }
                skipping = false
                let parts = head.components(separatedBy: CharacterSet(charactersIn: "—–")).map { $0.trimmingCharacters(in: .whitespaces) }
                var version = parts.first ?? String(head)
                if version.hasPrefix("v") { version.removeFirst() }
                out.append(ReleaseNote(version: version, date: parts.count > 1 ? formatDate(parts[1]) : nil, lines: []))
            } else if line.hasPrefix("- "), !out.isEmpty, !skipping {
                out[out.count - 1].lines.append(String(line.dropFirst(2)))
            }
        }
        return out
    }

    /// "2026-11-16" as "November 16, 2026"; anything else as written.
    static func formatDate(_ s: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: s) else { return s }
        return d.formatted(date: .long, time: .omitted)
    }

    /// The app's CHANGELOG.md, if it ships in the bundle.
    static var bundled: [ReleaseNote] {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(text)
    }
}

struct ReleaseNotesHelp: View {
    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    var body: some View {
        let notes = ReleaseNotes.bundled
        HelpPage("Release Notes", subtitle: version.isEmpty ? nil : LocalizedStringKey("You have Version \(version).")) {
            if notes.isEmpty {
                NoirNote("The notes for every version are on macloving.app.")
            }
            ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("Version \(note.version)").font(Noir.sheetTitleFont).foregroundStyle(Noir.ink)
                        if let d = note.date { Text(d).noirCaption() }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(note.lines, id: \.self) { l in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Circle().fill(Noir.ink2).frame(width: 4, height: 4)
                                Text(l).font(.body).foregroundStyle(Noir.ink).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .noirCard()
            }
        }
    }
}

// MARK: Acknowledgements

struct AcknowledgementsHelp: View {
    @State private var expanded: Set<String> = []

    var body: some View {
        HelpPage("Acknowledgements", subtitle: "Sonique is built with these open-source libraries. Thank you to their authors.") {
            ForEach(BundledLibraries.all, id: \.name) { lib in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(lib.name).font(.body.weight(.semibold)).foregroundStyle(Noir.ink)
                        Text(lib.version).font(Noir.label(11)).foregroundStyle(Noir.ink2)
                    }
                    if lib.name.hasPrefix("LAME") {
                        Text("LAME is free software under the GNU Library General Public License, version 2 or later. Sonique uses it unmodified as a separate library, SoniqueLAME.framework, inside Sonique.app, which you can replace with your own build. Its source code is available at lame.sourceforge.io.")
                            .font(.body).foregroundStyle(Noir.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                    NoirDisclosure("License", isExpanded: Binding(get: { expanded.contains(lib.name) }, set: { v in
                        if v { expanded.insert(lib.name) } else { expanded.remove(lib.name) }
                    })) {
                        Text(lib.license)
                            .font(Noir.code(10.5))
                            .foregroundStyle(Noir.ink2)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(14)
                .noirCard()
            }
        }
    }
}
