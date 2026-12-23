import AppKit
import SoniqueCore
import SoniqueIO
import SwiftUI
import UniformTypeIdentifiers

extension ExportPreset {
    /// The preset whose settings these are, or Custom: so Save as opens on what was used last (S-16).
    static func matching(_ s: ExportSettings, projectRate: Double) -> ExportPreset {
        allCases.first { $0.settings(projectRate: projectRate) == s } ?? .custom
    }
}

/// The File section both export sheets share (S-18): Save as (a preset), the format line, and the format
/// and quality settings under a disclosure.
struct ExportFileSection: View {
    @Binding var settings: ExportSettings
    @Binding var preset: ExportPreset
    let projectRate: Double
    let footer: String
    @State private var showAdvanced = false

    var body: some View {
        NoirSection("File", footer: LocalizedStringKey(footer)) {
            NoirPicker("Save as", selection: $preset) {
                ForEach(ExportPreset.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            NoirNote(verbatim: "\(settings.format.displayName) · \(settings.channelCount == 1 ? "Mono" : "Stereo") · \(ProjectRates.label(settings.sampleRate))")
        }
        .onChange(of: preset) { _, value in
            if let chosen = value.settings(projectRate: projectRate) { settings = chosen }
            if value == .custom { showAdvanced = true }
        }
        NoirDisclosure("Format and quality settings", isExpanded: $showAdvanced) {
            ExportSettingsForm(settings: Binding(get: { settings }, set: { settings = $0; preset = .custom }), projectRate: projectRate)
        }
    }
}

/// Export, Export Selected Audio, Export Selected Tracks and Share (S-16, S-17, S-19): what to export (scopes
/// that can't be used say why), the file, the options, and "Show in Finder when done". The primary is
/// "Export…" (then the save panel) or "Share…". The result is a banner with Show in Finder.
struct ExportSheet: View {
    @Bindable var model: DocumentModel
    let isShare: Bool
    @State private var scope: ExportScope
    @State private var preset = ExportPreset.custom
    @State private var showOptions = false
    @State private var loadedSettings = false
    @State private var settings = ExportSettings.defaults(for: .wav)
    @State private var includeMaster = true
    @State private var normalize = false
    @State private var trimSilence = false
    @State private var reveal = false
    @State private var writeMetadata = true
    @State private var editingMetadata = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.noirSheetMaxHeight) private var maxHeight

    init(model: DocumentModel, scope: ExportScope, share: Bool = false) {
        self.model = model
        isShare = share
        _scope = State(initialValue: share ? .project : scope)
    }

    private var range: TimeRange? { model.exportRange(for: scope) }
    private var duration: Double { range?.duration ?? model.project.duration }

    /// Why Export cannot run, shown as the first row.
    var disabledReason: String? { model.exportUnavailableReason(for: scope) }

    var body: some View {
        NoirSheet(title, systemImage: isShare ? "square.and.arrow.up.circle" : "square.and.arrow.up",
                  caption: DocumentModel.durationLabel(duration), width: .medium,
                  primaryTitle: isShare ? "Share…" : "Export…", primaryDisabledReason: disabledReason, primary: { export() }, secondary: {
                      if settings.format.supportsMetadata {
                          Button("File Details…") { editingMetadata = true }.buttonStyle(.noirLarge)
                      }
                  }) {
            NoirSection("What to export", footer: "Export creates an audio file. Save keeps your tracks and edits for later.") {
                if !isShare {
                    NoirPicker("Audio", selection: $scope, isOptionEnabled: { model.scopeUnavailableNote($0) == nil }) {
                        ForEach(ExportScope.allCases, id: \.self) { sc in
                            let why = model.scopeUnavailableNote(sc)
                            Text(why.map { "\(sc.title) (\($0))" } ?? sc.title).tag(sc).disabled(why != nil)
                        }
                    }
                }
                NoirNote(verbatim: model.exportDescription(for: scope))
                if scope != .selection { NoirNote("Echo and reverb decay is included after the audio ends.") }
                if model.project.audioTracks.contains(where: { $0.isMuted || $0.isSoloed }) {
                    NoirNote("Mute and Solo affect this export, just as they affect playback.")
                }
            }
            ExportFileSection(settings: $settings, preset: $preset, projectRate: model.project.sampleRate, footer: estimate)
            if !isShare {
                NoirSection { Toggle("Show in Finder when done", isOn: $reveal) }
            }
            NoirDisclosure("More options", isExpanded: $showOptions) {
                NoirSection {
                    Toggle("Include Master effects", isOn: $includeMaster)
                    Toggle("Make it as loud as possible without distortion", isOn: $normalize)
                    Toggle("Remove silence at the start and end", isOn: $trimSilence)
                    if settings.format.supportsMetadata {
                        Toggle(settings.format.supportsChapters ? "Include file details and chapters" : "Include file details", isOn: $writeMetadata)
                    }
                }
            }
        }
        .sheet(isPresented: $editingMetadata) {
            // The window's height cap and background reach a sheet opened from a sheet too (S-21).
            MetadataEditorSheet(model: model).environment(\.noirSheetMaxHeight, maxHeight).presentationBackground(Noir.sheet)
        }
        .onAppear {
            guard !loadedSettings else { return }
            loadedSettings = true
            settings = model.lastExportSettings
            if model.settings.prefs.importExport.lastExportSettingsJSON == nil {
                settings = ExportPreset.quality.settings(projectRate: model.project.sampleRate) ?? settings
            }
            preset = .matching(settings, projectRate: model.project.sampleRate)
            let p = model.settings.prefs.importExport
            includeMaster = p.includeMasterEffects
            normalize = p.normalizeOnExport
            trimSilence = p.trimSilenceOnExport
            reveal = p.revealInFinderAfterExport
            if model.scopeUnavailableNote(scope) != nil { scope = .project }
        }
    }

    private var title: String {
        if isShare { return "Share" }
        switch scope {
        case .project: return "Export Audio"
        case .selection: return "Export Selected Audio"
        case .tracks: return "Export Selected Tracks"
        }
    }

    private var estimate: String {
        "About " + ByteCountFormatter.string(fromByteCount: Int64(settings.estimatedBytesPerSecond * duration), countStyle: .file)
    }

    private func export() {
        guard disabledReason == nil else { return }
        let url: URL
        if isShare {
            url = model.newShareURL(fileExtension: settings.format.fileExtension)
        } else {
            let panel = NSSavePanel()
            panel.title = "Export Audio"
            panel.prompt = "Export"
            let name = model.fileURL?.deletingPathExtension().lastPathComponent ?? model.displayName
            panel.nameFieldStringValue = "\(name).\(settings.format.fileExtension)"
            if let t = UTType(filenameExtension: settings.format.fileExtension) { panel.allowedContentTypes = [t] }
            guard panel.runModal() == .OK, let chosen = panel.url else { return }
            url = chosen
        }
        model.rememberExportSettings(settings)
        model.settings.prefs.importExport.includeMasterEffects = includeMaster
        model.settings.prefs.importExport.normalizeOnExport = normalize
        model.settings.prefs.importExport.trimSilenceOnExport = trimSilence
        if !isShare { model.settings.prefs.importExport.revealInFinderAfterExport = reveal }
        let job = ExportJob(
            project: model.project, store: model.store.blocks, range: range,
            trackIDs: model.exportTrackIDs(for: scope),
            settings: settings, includeMasterEffects: includeMaster, normalize: normalize, trimSilence: trimSilence,
            metadata: writeMetadata ? model.project.metadata : ProjectMetadata(),
            chapters: writeMetadata ? model.chapters(in: range) : [], url: url, includeEffectTails: scope != .selection)
        dismiss()
        let reveal = isShare ? false : self.reveal
        let share = isShare
        Task { @MainActor in
            guard let done = await model.performExport(job, revealAfter: reveal, announce: !share) else { return }
            if share { model.showSharePicker(for: done) }
        }
    }
}

extension DocumentModel {
    /// Why an export scope can't be chosen right now, in a few words for the pop-up (S-16).
    func scopeUnavailableNote(_ scope: ExportScope) -> String? {
        switch scope {
        case .project: nil
        case .selection: selection.isCursor ? "nothing selected" : nil
        case .tracks: selectedAudioTracks.isEmpty ? "no track selected" : nil
        }
    }
}

extension ExportSettings {
    /// A rough size per second of the encoded file.
    var estimatedBytesPerSecond: Double {
        switch format {
        case .wav, .aiff, .caf: sampleRate * Double(channelCount * pcmFormat.bitDepth / 8)
        case .flac, .alac: sampleRate * Double(channelCount) * 1.2
        case .aac: aacMode == .vbr ? (64 + Double(aacVBRQuality) * 1.5) * 125 : Double(aacBitrate) * 125
        case .mp3: mp3Mode == .vbr ? Double(245 - mp3VBRQuality * 20) * 125 : Double(mp3Bitrate) * 125
        case .opus: Double(opusBitrate) * 125
        case .ogg: (64 + vorbisQuality * 24) * 125
        case .amr: 1600
        }
    }
}

/// File ▸ Export Multiple: split at markers or by tracks into a folder. The same File section and options
/// as Export (S-18); names from a template with an Insert menu; names made unique and existing files asked
/// about (S-04); "Exporting 3 of 10: name" while it runs, then one result banner.
struct ExportMultipleSheet: View {
    @Bindable var model: DocumentModel
    enum SplitBy: String, CaseIterable { case labels = "Markers", tracks = "Tracks" }
    @State private var settings = ExportSettings.defaults(for: .wav)
    @State private var preset = ExportPreset.custom
    @State private var splitBy = SplitBy.labels
    @State private var template = "{number} - {marker}"
    @State private var includeAudioBeforeFirst = false
    @State private var includeMaster = true
    @State private var normalize = false
    @State private var reveal = true
    @Environment(\.dismiss) private var dismiss

    struct Item { var name: String; var range: TimeRange; var tracks: Set<TrackID>?; var title: String }

    private var items: [Item] {
        switch splitBy {
        case .labels:
            let labels = model.project.tracks.filter { $0.kind == .label }.flatMap(\.labels).sorted { $0.start < $1.start }
            var out = [Item]()
            if includeAudioBeforeFirst, let f = labels.first, f.start > 0.01 { out.append(Item(name: "", range: TimeRange(0, f.start), tracks: nil, title: "Intro")) }
            for (i, l) in labels.enumerated() {
                let end = l.isPoint ? (labels.dropFirst(i + 1).first?.start ?? model.project.duration) : l.end
                guard end - l.start > 0.001 else { continue }
                out.append(Item(name: "", range: TimeRange(l.start, end), tracks: nil, title: l.text.isEmpty ? "Untitled" : l.text))
            }
            return out
        case .tracks:
            return model.project.audioTracks.filter { !$0.clips.isEmpty }.map { Item(name: "", range: TimeRange(0, model.project.duration), tracks: [$0.id], title: $0.name) }
        }
    }

    /// The audio tracks' names, for {track} when splitting at markers.
    private var trackNames: String { model.project.audioTracks.map(\.name).joined(separator: ", ") }

    private func fileName(_ item: Item, _ index: Int) -> String {
        let n = String(format: "%02d", index + 1)
        let name = template
            .replacingOccurrences(of: "{number}", with: n)
            .replacingOccurrences(of: "{marker}", with: splitBy == .labels ? item.title : "")
            .replacingOccurrences(of: "{label}", with: splitBy == .labels ? item.title : "") // 1.1.1 templates
            .replacingOccurrences(of: "{track}", with: splitBy == .tracks ? item.title : trackNames)
            .replacingOccurrences(of: "{project}", with: model.displayName)
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(safe).\(settings.format.fileExtension)"
    }

    /// Every item's file name, made unique by adding " 2", " 3" (S-04).
    private var fileNames: [String] { Self.uniqueFileNames(items.enumerated().map { fileName($1, $0) }) }

    static func uniqueFileNames(_ names: [String]) -> [String] {
        var used = Set<String>()
        return names.map { name in
            let url = URL(fileURLWithPath: name)
            let ext = url.pathExtension, base = url.deletingPathExtension().lastPathComponent
            var candidate = name, n = 2
            while used.contains(candidate.lowercased()) {
                candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
                n += 1
            }
            used.insert(candidate.lowercased())
            return candidate
        }
    }

    /// Names that already exist in `folder`.
    static func existingNames(_ names: [String], in folder: URL) -> [String] {
        names.filter { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
    }

    /// The question asked before files in `folder` are replaced, or nil when none would be (S-04).
    static func replaceConfirmation(_ names: [String], in folder: URL) -> UserConfirmation? {
        let existing = existingNames(names, in: folder)
        guard !existing.isEmpty else { return nil }
        return UserConfirmation(
            title: existing.count == 1 ? "Replace “\(existing[0])” in “\(folder.lastPathComponent)”?" : "Replace \(existing.count) files in “\(folder.lastPathComponent)”?",
            message: "Files with the same names are already there. Replacing them can't be undone.",
            action: "Replace", destructive: true)
    }

    static func filesCaption(_ n: Int) -> String { n == 1 ? "1 FILE" : "\(n) FILES" }

    private var hasMuteOrSolo: Bool { model.project.audioTracks.contains { $0.isMuted || $0.isSoloed } }

    var body: some View {
        let all = items
        NoirSheet("Export Multiple", systemImage: "square.stack.3d.down.forward", caption: Self.filesCaption(all.count), width: .medium,
                  primaryTitle: "Export…",
                  primaryDisabledReason: all.isEmpty ? (splitBy == .labels ? "Add markers to split at first, or split by tracks." : "No track has audio yet.") : nil,
                  primary: { export() }) {
            NoirSection("Split") {
                NoirRow("Split files at") {
                    NoirSegmented("Split files at", selection: $splitBy) { ForEach(SplitBy.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                }
                if splitBy == .labels { Toggle("Include audio before the first marker", isOn: $includeAudioBeforeFirst) }
                NoirRow("File names") {
                    HStack(spacing: 6) {
                        TextField("File name template", text: $template).frame(maxWidth: 200)
                        // Tokens from a menu instead of a list to type (S-18).
                        Menu("Insert") {
                            Button("Number") { template += "{number}" }
                            Button("Marker") { template += "{marker}" }.disabled(splitBy != .labels)
                            Button("Track") { template += "{track}" }
                            Button("Project") { template += "{project}" }
                        }
                        .menuStyle(.button).buttonStyle(.noirCompact).menuIndicator(.hidden).fixedSize()
                    }
                }
            }
            ExportFileSection(settings: $settings, preset: $preset, projectRate: model.project.sampleRate, footer: "Each file is exported on its own.")
            NoirSection("Options") {
                Toggle("Include Master effects", isOn: $includeMaster)
                Toggle("Make each file as loud as possible without distortion", isOn: $normalize)
                Toggle("Show in Finder when done", isOn: $reveal)
            }
            NoirSection("Files") {
                if all.isEmpty {
                    NoirNote(splitBy == .labels ? "There are no markers to split at. Add markers, or split by tracks." : "No track has audio yet.")
                }
                if splitBy == .tracks {
                    NoirNote("Each track is exported on its own. Mute and Solo are ignored.")
                } else if hasMuteOrSolo {
                    NoirNote("Muted tracks are left out of every file, and only soloed tracks are heard.")
                }
                let names = fileNames
                ForEach(Array(all.prefix(12).enumerated()), id: \.offset) { i, item in
                    NoirRow(verbatim: names[i]) { Text(DocumentModel.durationLabel(item.range.duration)).font(Noir.label(11)).foregroundStyle(Noir.ink2) }
                }
                if all.count > 12 { NoirNote(verbatim: "And \(all.count - 12) more.") }
            }
        }
        .onAppear {
            settings = model.lastExportSettings
            preset = .matching(settings, projectRate: model.project.sampleRate)
            template = model.settings.prefs.importExport.exportMultipleNameTemplate
            includeMaster = model.settings.prefs.importExport.includeMasterEffects
        }
    }

    private func export() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Export Here")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let names = fileNames
        if let ask = Self.replaceConfirmation(names, in: folder) {
            guard model.confirm(ask) else { return }
        }
        let separateTracks = splitBy == .tracks
        model.rememberExportSettings(settings)
        model.settings.prefs.importExport.exportMultipleNameTemplate = template
        let jobs = items.enumerated().map { i, item in
            ExportJob(project: model.project, store: model.store.blocks, range: item.range, trackIDs: item.tracks, settings: settings,
                      includeMasterEffects: includeMaster, normalize: normalize, trimSilence: false,
                      metadata: { var m = model.project.metadata; m.title = item.title; m.trackNumber = "\(i + 1)"; return m }(),
                      chapters: [], url: folder.appending(path: names[i]), respectMuteSolo: !separateTracks, includeEffectTails: separateTracks)
        }
        dismiss()
        let reveal = self.reveal
        Task { @MainActor in
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() } }
            var done = 0
            for (i, job) in jobs.enumerated() {
                let title = "Exporting \(i + 1) of \(jobs.count): \(job.url.lastPathComponent)"
                guard await model.performExport(job, revealAfter: false, announce: false, title: title) != nil else { break }
                done += 1
            }
            guard done > 0 else { return }
            if reveal && done == jobs.count { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            model.banner(Banner(done == jobs.count ? "Exported \(done) \(done == 1 ? "file" : "files") to “\(folder.lastPathComponent)”." : "Exported \(done) of \(jobs.count) files to “\(folder.lastPathComponent)”.",
                                style: done == jobs.count ? .result : .warning, actionTitle: "Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            })
        }
    }
}

extension DocumentModel {
    /// File ▸ Share…: the Export sheet in share mode; the file goes to a temporary folder that is removed when
    /// the next share starts or the window closes (S-19).
    public func exportAndShare() {
        sheet = .share
    }

    func newShareURL(fileExtension: String) -> URL {
        removeShareFolders()
        let dir = FileManager.default.temporaryDirectory.appending(path: "Share-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        shareFolders.append(dir)
        let name = fileURL?.deletingPathExtension().lastPathComponent ?? displayName
        return dir.appending(path: "\(name).\(fileExtension)")
    }

    public func removeShareFolders() {
        for d in shareFolders { try? FileManager.default.removeItem(at: d) }
        shareFolders = []
    }

    func showSharePicker(for url: URL) {
        guard let view = NSApp.keyWindow?.contentView else { return }
        let picker = NSSharingServicePicker(items: [url])
        picker.show(relativeTo: NSRect(x: view.bounds.maxX - 60, y: view.bounds.maxY - 10, width: 1, height: 1), of: view, preferredEdge: .minY)
    }
}
