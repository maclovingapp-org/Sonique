import AppKit
import SoniqueCore
import SoniqueScripting
import SwiftUI

// MARK: Export and Files

/// Importing, exporting behaviour, every default for new projects, recent projects and Sonique's folders
/// (A-13, A-31, A-32). What to export (effects, loudness, silence) is chosen in the Export sheet each time.
struct FilesPane: View {
    @Bindable var settings: AppSettings
    @State private var recentCount = 0
    private var e: Binding<Preferences.ImportExport> { $settings.prefs.importExport }
    private var i: Binding<Preferences.Interface> { $settings.prefs.interface }
    private var q: Binding<Preferences.Quality> { $settings.prefs.quality }

    var body: some View {
        NoirSection("Importing", footer: "Help › Formats Sonique Opens lists every format and the other things you can import.") {
            NoirPicker("Several files go", selection: e.importMode) {
                Text("On separate tracks").tag(Preferences.ImportExport.ImportMode.separateTracks)
                Text("One after another on one track").tag(Preferences.ImportExport.ImportMode.sequential)
            }
            NoirRow("Keep each file's own sample rate", detail: "Off converts imported audio to the project's rate; on converts it as it plays") {
                Toggle("Keep each file's own sample rate", isOn: q.keepNativeRateOnImport).labelsHidden()
            }
        }
        NoirSection("Exporting") {
            Toggle("Show the file in Finder when done", isOn: e.revealInFinderAfterExport)
            Toggle("Notify me when a long export finishes", isOn: e.notifyOnLongExports)
        }
        NoirSection("New projects", footer: "Each project keeps its own settings; these are where new ones start.") {
            NoirPicker("Sample rate", selection: q.defaultSampleRate) {
                ForEach([8_000.0, 16_000, 22_050, 32_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000], id: \.self) {
                    Text(ProjectRates.label($0)).tag($0)
                }
            }
            NoirPicker("Sample format", selection: q.defaultSampleFormat) {
                ForEach(SampleFormat.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            NumberSetting(title: "Tempo", value: i.defaultTempo, range: 20...400, step: 1, unit: "BPM", fractionDigits: 0)
            NoirRow("Time signature") {
                HStack(spacing: 6) {
                    NoirPopup("Beats", selection: i.defaultTimeSignatureUpper, maxWidth: 80) { ForEach(1...16, id: \.self) { Text("\($0)").tag($0) } }
                    Text("/").foregroundStyle(Noir.ink2)
                    NoirPopup("Note value", selection: i.defaultTimeSignatureLower, maxWidth: 80) { ForEach([2, 4, 8, 16], id: \.self) { Text("\($0)").tag($0) } }
                }
            }
            NoirPicker("Time format", selection: i.timeFormat) {
                ForEach(TimeFormat.allCases) { Text($0.rawValue).tag($0) }
            }
        }
        NoirSection("Recent projects") {
            NoirRow("Remembered") { Text("\(recentCount)").font(Noir.label(12)).foregroundStyle(Noir.ink2) }
            NoirRow("Forget them") {
                // Like File › Open Recent › Clear Menu: no question (A-35).
                Button("Clear Recent Projects") {
                    AppController.shared.host?.clearRecentDocuments()
                    recentCount = 0
                }
                .buttonStyle(.noirCompact)
                .disabled(recentCount == 0)
            }
        }
        DirectoriesSection()
            .onAppear { recentCount = AppController.shared.host?.recentDocumentURLs().count ?? 0 }
    }
}

/// Sonique's folders and its working files.
struct DirectoriesSection: View {
    @State private var workingSize: Int64?
    @State private var cleaned: Int64?
    @State private var confirmCleanUp = false

    private static var support: URL { URL.applicationSupportDirectory.appending(path: "Sonique", directoryHint: .isDirectory) }
    static var working: URL { support.appending(path: "Working", directoryHint: .isDirectory) }

    var body: some View {
        NoirSection("Locations") {
            FolderRow(title: "Effect presets", url: Self.support.appending(path: "Presets", directoryHint: .isDirectory))
            FolderRow(title: "Macros", url: MacroLibrary.defaultDirectory)
            FolderRow(title: "Working files", url: Self.working)
        }
        NoirSection("Working files", footer: "Unsaved audio and undo history live here while a project is open. Clean Up removes what closed projects left behind and keeps open projects and recording recovery files.") {
            NoirRow("Size") {
                Text(workingSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Measuring")
                    .font(Noir.label(12)).foregroundStyle(Noir.ink2)
            }
            NoirRow("Clean up", detailText: cleaned.map { "Freed \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file))." }) {
                Button("Clean Up") { confirmCleanUp = true }.buttonStyle(.noirCompact)
            }
        }
        .task { await measure() }
        .confirmationDialog("Clean up working files?", isPresented: $confirmCleanUp) {
            Button("Clean Up", role: .destructive) {
                cleaned = Self.cleanUpWorkingFiles()
                Task { await measure() }
            }
        } message: {
            Text("Files left by closed projects are deleted. Open projects and recording recovery files are kept. This cannot be undone.")
        }
    }

    private func measure() async {
        let url = Self.working
        workingSize = await Task.detached(priority: .utility) { Self.size(of: url) }.value
    }

    /// Removes working folders of projects that are no longer open, unless they hold recording recovery files.
    static func cleanUpWorkingFiles() -> Int64 {
        let fm = FileManager.default
        let inUse = Set((AppController.shared.host?.allDocumentModels() ?? []).map { $0.store.blocks.workingDirectory.standardizedFileURL.path })
        guard let folders = try? fm.contentsOfDirectory(at: working, includingPropertiesForKeys: nil) else { return 0 }
        var freed: Int64 = 0
        for folder in folders where !inUse.contains(folder.standardizedFileURL.path) {
            let recovery = folder.appending(path: "Recovery", directoryHint: .isDirectory)
            if let items = try? fm.contentsOfDirectory(atPath: recovery.path(percentEncoded: false)), !items.isEmpty { continue }
            let size = Self.size(of: folder)
            if (try? fm.removeItem(at: folder)) != nil { freed += size }
        }
        return freed
    }

    nonisolated static func size(of url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in e {
            total += Int64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}

private struct FolderRow: View {
    let title: LocalizedStringKey
    let url: URL

    var body: some View {
        NoirRow(title, detailText: PathDisplay.abbreviate(url)) {
            Button("Show in Finder") {
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            .buttonStyle(.noirCompact)
        }
    }
}
