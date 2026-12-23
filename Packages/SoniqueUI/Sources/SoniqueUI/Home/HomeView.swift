import AppKit
import SoniqueCore
import SwiftUI
import UniformTypeIdentifiers

/// The Home window: start a project, record straight away, open a file or the demo, or pick up a recent
/// project. Recent projects come first with their saved waveform; templates follow. Arrow keys move
/// between rows and Return opens. Dropping audio files or projects on it opens them.
public struct HomeView: View {
    @Bindable private var settings = AppSettings.shared
    @State private var recents: [RecentProject] = []
    @State private var search = ""
    @State private var dropTargeted = false
    @State private var selection: HomeRowID?
    @State private var dropRefused = false
    @FocusState private var listFocused: Bool

    public init() {}

    private var host: (any AppHost)? { AppController.shared.host }

    private var filteredRecents: [RecentProject] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return recents }
        return recents.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.folder.localizedCaseInsensitiveContains(q) }
    }

    /// Every row the arrow keys move through, in order.
    private var rowOrder: [HomeRowID] {
        filteredRecents.map { .recent($0.url) } + ProjectTemplate.homeTemplates.map { .template($0) }
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 260)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        recentSection
                        templateSection
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .focusable()
                .focused($listFocused)
                .focusEffectDisabled()
                .onKeyPress(.downArrow) { move(1, proxy); return .handled }
                .onKeyPress(.upArrow) { move(-1, proxy); return .handled }
                .onKeyPress(.return) { openSelection(); return .handled }
                // The keyboard works at once: the list has focus and the first row is chosen (A-16).
                .onAppear {
                    listFocused = true
                    if selection == nil { selection = rowOrder.first }
                }
            }
            .noirTray()
            .padding(.vertical, 12)
            .padding(.trailing, 12)
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: Noir.radiusPanel, style: .continuous)
                    .strokeBorder(Noir.ink, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(6)
                    .overlay(Text("Drop to open").noirCaption(11, color: Noir.ink).padding(8).background(Noir.keyShape.fill(Noir.tray)))
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for p in providers {
                    if let data = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data,
                       let url = URL(dataRepresentation: data, relativeTo: nil) { urls.append(url) }
                    else if let url = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? URL { urls.append(url) }
                }
                let openable = urls.filter(HomeView.canOpen)
                if !openable.isEmpty {
                    host?.open(urls: openable)
                } else if !urls.isEmpty {
                    // A drop Home can't use says so for a few seconds (A-17).
                    dropRefused = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(4))
                        dropRefused = false
                    }
                }
            }
            return providers.contains { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in reload() }
        .background(Noir.body.ignoresSafeArea())
        .noirScreen()
        .noirWindowBackground()
    }

    /// Projects, Audacity projects and audio files Sonique opens (A-17).
    static func canOpen(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == ProjectPackage.fileExtension || ext == "aup3" || ext == "aup4" { return true }
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .audio) || type.conforms(to: .audiovisualContent)
    }

    private func reload() {
        let urls = host?.recentDocumentURLs() ?? []
        recents = urls.map(RecentProject.init(url:))
        Task {
            let loaded = await RecentProject.load(urls)
            recents = loaded
        }
    }

    private func move(_ d: Int, _ proxy: ScrollViewProxy) {
        let order = rowOrder
        guard !order.isEmpty else { return }
        let i = selection.flatMap { order.firstIndex(of: $0) } ?? (d > 0 ? -1 : order.count)
        let n = min(max(i + d, 0), order.count - 1)
        selection = order[n]
        proxy.scrollTo(order[n])
    }

    private func openSelection() {
        switch selection {
        case let .recent(url): host?.open(urls: [url])
        case let .template(t): host?.newDocument(template: t, startRecording: false)
        case nil: break
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
                .padding(.top, 44)
            Text("Sonique").font(Noir.pageTitleFont).foregroundStyle(Noir.ink).padding(.top, 10)
            Text("Record, edit and mix audio.").font(Noir.detailFont).foregroundStyle(Noir.ink2).padding(.bottom, 22)

            VStack(alignment: .leading, spacing: 8) {
                Button { host?.openDocumentPanel() } label: { Label("Open File…", systemImage: "folder").frame(maxWidth: .infinity) }
                    .buttonStyle(NoirKeyStyle(.prominent, size: .large, expands: true))
                    .help(ConsoleShortcuts.help("Open an audio file to edit, or continue a saved project", "file.open"))
                    .accessibilityIdentifier("home.open")
                    .accessibilityLabel("Open audio or a project")
                Text("Audio files or Sonique projects").font(Noir.detailFont).foregroundStyle(Noir.ink2).padding(.leading, 4)
                Button { host?.newDocument(template: nil, startRecording: true) } label: { Label("New Recording", systemImage: "record.circle").frame(maxWidth: .infinity) }
                    .buttonStyle(NoirKeyStyle(size: .large, expands: true))
                    .help("Create a project, check the microphone and its level, then start recording")
                    .accessibilityIdentifier("home.record")
                Button { host?.newDocument(template: nil, startRecording: false) } label: { Label("New Project", systemImage: "doc.badge.plus").frame(maxWidth: .infinity) }
                    .buttonStyle(NoirKeyStyle(size: .large, expands: true))
                    .help(ConsoleShortcuts.help("Start a project to combine audio files and recordings", "file.new"))
                    .accessibilityIdentifier("home.new")
                Button("Open the Demo Project") { QuickStart.openDemo(host: host) }
                    .buttonStyle(.plain)
                    .font(.body)
                    .foregroundStyle(Noir.ink)
                    .underline()
                    .padding(.top, 4)
                    .padding(.leading, 4)
                    .help("A sample with a voice, music and chapters, and the five-step Quick Start")
                    .accessibilityIdentifier("home.demo")
            }

            Spacer(minLength: 16)

            Label(dropRefused ? "Sonique can't open that. Drop audio files or Sonique projects." : "Drop audio files or projects here to open them.",
                  systemImage: dropRefused ? "exclamationmark.triangle" : "arrow.down.doc")
                .font(Noir.detailFont)
                .foregroundStyle(dropRefused ? Noir.warn : Noir.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 12)
            Toggle("Show Home when Sonique opens", isOn: $settings.prefs.interface.showHomeOnLaunch)
                .font(Noir.detailFont)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
        .environment(\.noirSurface, .body)
    }

    // MARK: Recent

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Recent").noirCaption(11, color: Noir.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                if !recents.isEmpty {
                    NoirSearchField("Search recent", text: $search).frame(maxWidth: 220)
                    // Like File › Open Recent › Clear Menu: no question; the files are not touched (A-35, A-37).
                    Button("Clear List") { host?.clearRecentDocuments(); reload() }.buttonStyle(.noirCompact).help("Clear the Recent list. The files are not touched.")
                }
            }
            if recents.isEmpty {
                NoirEmptyState("Projects and audio files you open appear here.", systemImage: "clock")
                    .frame(minHeight: 120)
                    .noirCard()
            } else if filteredRecents.isEmpty {
                NoirNote(verbatim: "No recent project matches “\(search)”.")
            } else {
                LazyVStack(spacing: 2) {
                    ForEach(filteredRecents) { r in
                        RecentRow(project: r, isSelected: selection == .recent(r.url),
                                  open: { host?.open(urls: [r.url]) },
                                  remove: { remove(r.url) })
                            .id(HomeRowID.recent(r.url))
                    }
                }
            }
        }
    }

    private func remove(_ url: URL) {
        let keep = (host?.recentDocumentURLs() ?? []).filter { $0 != url }
        host?.clearRecentDocuments()
        for u in keep.reversed() { NSDocumentController.shared.noteNewRecentDocumentURL(u) }
        reload()
    }

    // MARK: Templates

    private var templateSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Templates").noirCaption(11, color: Noir.ink).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 8)], spacing: 8) {
                ForEach(ProjectTemplate.homeTemplates) { t in
                    TemplateCard(template: t, isSelected: selection == .template(t)) { host?.newDocument(template: t, startRecording: false) }
                        .id(HomeRowID.template(t))
                }
            }
        }
    }
}

/// A row the keyboard can select.
enum HomeRowID: Hashable {
    case recent(URL)
    case template(ProjectTemplate)
}

/// A recent project's details, read from its package off the main thread.
struct RecentProject: Identifiable, Hashable, Sendable {
    let url: URL
    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
    var folder: String { PathDisplay.abbreviate(url.deletingLastPathComponent()) }
    var duration: Double?
    var modified: Date?
    var thumbnail: Data?
    var missing = false
    var isProject: Bool { url.pathExtension.lowercased() == ProjectPackage.fileExtension }

    init(url: URL) { self.url = url }

    static func load(_ urls: [URL]) async -> [RecentProject] {
        await Task.detached(priority: .utility) {
            urls.map { url in
                var r = RecentProject(url: url)
                let path = url.path(percentEncoded: false)
                guard FileManager.default.fileExists(atPath: path) else { r.missing = true; return r }
                r.modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if r.isProject {
                    let m = ProjectPackage.readManifest(at: url)
                    r.duration = m?.duration
                    r.modified = m?.modified ?? r.modified
                    r.thumbnail = try? Data(contentsOf: ProjectPackage.thumbnailURL(in: url))
                }
                return r
            }
        }.value
    }
}

/// A recent project: its saved waveform, name, folder, length and date. Remove shows on hover; a
/// missing file says so and offers only Remove.
private struct RecentRow: View {
    let project: RecentProject
    let isSelected: Bool
    let open: () -> Void
    let remove: () -> Void
    @State private var hover = false

    var body: some View {
        NoirListRow(isSelected: isSelected) {
            HStack(spacing: 12) {
                thumbnail
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name).font(.body.weight(.medium)).foregroundStyle(project.missing ? Noir.ink2 : Noir.ink).lineLimit(1).truncationMode(.tail)
                    // An audio file opens as a new project, not as the edits made last time (A-19).
                    Text(project.missing ? "Missing: moved or deleted" : (project.isProject ? project.folder : "Audio file · opens as a new project"))
                        .font(Noir.detailFont).foregroundStyle(project.missing ? Noir.warn : Noir.ink2).lineLimit(1).truncationMode(.middle)
                }
                .help(project.url.path(percentEncoded: false))
                Spacer(minLength: 8)
                if !project.missing {
                    VStack(alignment: .trailing, spacing: 2) {
                        if let d = project.duration { Text(Duration.seconds(d).formatted(.time(pattern: .minuteSecond))).font(Noir.label(11)).foregroundStyle(Noir.ink) }
                        if let m = project.modified { Text(m, format: .relative(presentation: .named)).font(Noir.detailFont).foregroundStyle(Noir.ink2) }
                    }
                }
                Button(action: remove) { Image(systemName: "xmark") }
                    .buttonStyle(NoirTrayKeyStyle(width: 24, height: 24))
                    .opacity(hover || project.missing || isSelected ? 1 : 0)
                    .help("Remove from Recent")
                    .accessibilityLabel("Remove \(project.name) from Recent")
            }
        }
        .onHover { hover = $0 }
        .onTapGesture { if !project.missing { open() } }
        .contextMenu {
            Button("Open") { open() }.disabled(project.missing)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.url]) }.disabled(project.missing)
            Button("Remove from Recent") { remove() }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(project.missing ? "\(project.name), missing" : project.name))
        .accessibilityAction { if !project.missing { open() } }
        .accessibilityAction(named: "Remove from Recent", remove)
    }

    @ViewBuilder private var thumbnail: some View {
        let shape = RoundedRectangle(cornerRadius: Noir.radiusTag, style: .continuous)
        Group {
            if let d = project.thumbnail, let img = NSImage(data: d) {
                Image(nsImage: img).resizable().scaledToFill()
            } else if project.missing {
                Image(systemName: "questionmark.folder").foregroundStyle(Noir.ink2)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: project.url.path(percentEncoded: false))).resizable().scaledToFit().padding(4)
            }
        }
        .frame(width: 72, height: 36)
        .background(shape.fill(Noir.tray))
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}

/// A template: a sketch of the tracks it creates, its name and what it sets up.
private struct TemplateCard: View {
    let template: ProjectTemplate
    let isSelected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                TrackSketch(template: template).frame(width: 52, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(template.title).font(.body.weight(.medium)).foregroundStyle(Noir.ink)
                    Text(template.subtitle).font(Noir.detailFont).foregroundStyle(Noir.ink2).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous).fill(isSelected ? Noir.cardSelected : (hover ? Noir.cardHover : Noir.card)))
            .overlay(RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous).strokeBorder(isSelected ? Noir.selectedBorder.color : Noir.cardBorder, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(Text("\(template.title) template"))
        .accessibilityHint(Text(template.subtitle))
    }
}

/// Small regions for the tracks a template creates, in their colours: taller for stereo, a row of ticks for labels.
private struct TrackSketch: View {
    let template: ProjectTemplate

    var body: some View {
        let kinds = template.trackSketch
        VStack(spacing: 2) {
            ForEach(Array(kinds.enumerated()), id: \.offset) { i, k in
                let color = SoniquePalette.color(.automatic(index: i))
                switch k {
                case .mono: Capsule().fill(color).frame(height: 5)
                case .stereo: Capsule().fill(color).frame(height: 8)
                case .labels: HStack(spacing: 6) { ForEach(0..<4, id: \.self) { _ in Capsule().fill(Noir.ink2).frame(width: 2, height: 5) } }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(6)
        .frame(maxHeight: .infinity, alignment: .center)
        .background(RoundedRectangle(cornerRadius: Noir.radiusTag, style: .continuous).fill(Noir.tray))
        .accessibilityHidden(true)
    }
}
