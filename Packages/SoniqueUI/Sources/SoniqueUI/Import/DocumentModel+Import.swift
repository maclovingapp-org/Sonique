import AppKit
import SoniqueCore
import SoniqueIO
import UniformTypeIdentifiers

extension DocumentModel {
    private static let labelExtensions: Set<String> = ["txt"]
    private static let audacityExtensions: Set<String> = ["aup3", "aup4"]

    /// Imports files dropped/opened/pasted at `time`. Audio files stream in with a live
    /// waveform; label files and Audacity projects are recognised by type.
    @discardableResult
    public func importFiles(_ urls: [URL], at time: Double, intoSelectedTrack: Bool, adoptMetadata: Bool = false) -> Task<Void, Never>? {
        if let reason = editingBlockedReason, sheet == nil {
            toast(reason, style: .warning)
            return nil
        }
        guard pendingImport == nil, hud == nil else {
            toast("Wait for the current task to finish, or cancel it.", style: .warning)
            return nil
        }
        var audio = [URL]()
        for url in urls {
            let ext = url.pathExtension.lowercased()
            if ext == ProjectPackage.fileExtension {
                AppController.shared.host?.open(urls: [url])
            } else if DocumentModel.audacityExtensions.contains(ext) {
                importAudacityProject(url)
            } else if DocumentModel.labelExtensions.contains(ext), (try? LabelFile.read(from: url))?.isEmpty == false {
                importLabels(url)
            } else {
                audio.append(url)
            }
        }
        guard !audio.isEmpty else { return nil }
        let sequential = settings.prefs.importExport.importMode == .sequential && audio.count > 1
        let target = intoSelectedTrack ? selectedAudioTracks.first?.id : nil
        importBatchCancelled = false
        // In a project with no audio yet, files start at 0:00 (S-28).
        let startTime = hasAudioContent ? time : 0
        let task = Task { @MainActor in
            defer { pendingImport = nil }
            var cursor = startTime
            var trackForSequential: TrackID? = target
            for (i, url) in audio.enumerated() {
                guard !Task.isCancelled else { break }
                let counter = audio.count > 1 ? "Importing \(i + 1) of \(audio.count): " : "Importing "
                let outcome = await importAudioFile(url, at: cursor, trackID: sequential ? trackForSequential : target, titlePrefix: counter, adoptMetadata: adoptMetadata && i == 0)
                // Cancel stops the whole batch, not just this file (S-03), even when it lands just after a
                // file finished decoding.
                if case .cancelled = outcome { break }
                if importBatchCancelled { break }
                guard case let .imported(imported) = outcome else { continue }
                if sequential {
                    cursor += Double(imported.frames) / imported.rate
                    trackForSequential = imported.trackID
                }
            }
        }
        pendingImport = task
        return task
    }

    /// Imports one audio file; returns where it landed.
    enum ImportOutcome {
        case imported((trackID: TrackID, frames: Int64, rate: Double))
        case failed
        case cancelled
    }

    @discardableResult
    func importAudioFile(_ url: URL, at time: Double, trackID: TrackID?, titlePrefix: String = "Importing ", adoptMetadata: Bool = false) async -> ImportOutcome {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        // The progress capsule is up before the file is opened, so nothing else can start meanwhile, and the
        // headers are read off the main thread: a slow or sleeping disk must not freeze the window.
        let hud = ProgressHUDState(title: titlePrefix + url.lastPathComponent, fraction: 0)
        self.hud = hud
        defer { if self.hud?.id == hud.id { self.hud = nil } }
        hud.cancel = { [weak self] in MainActor.assumeIsolated { self?.importBatchCancelled = true } }
        let info: AudioFileInfo
        do {
            info = try await Task.detached(priority: .userInitiated) { try AudioImport.probe(url) }.value
        } catch { present(error); return .failed }
        if importBatchCancelled || Task.isCancelled {
            toast("Import canceled.")
            return .cancelled
        }
        let targetRate: Double? = settings.prefs.quality.keepNativeRateOnImport ? nil : project.sampleRate
        let name = url.deletingPathExtension().lastPathComponent
        // Create (or reuse) the destination track now so the waveform can grow live. An empty, unlocked
        // track is always a valid destination and takes the file's channel count, so a template's prepared
        // track (its name, color, view and effects) is used whatever the file is (A-14).
        let emptyTarget = selectedAudioTracks.first { !$0.isLocked && $0.clips.isEmpty }
            ?? (!hasAudioContent ? project.audioTracks.first { !$0.isLocked && $0.clips.isEmpty } : nil)
        var resolvedTrackID = trackID ?? emptyTarget?.id
        var destinationNotice: String?
        if let id = resolvedTrackID, let track = project.track(id: id) {
            if track.isLocked {
                resolvedTrackID = nil
                destinationNotice = "Added a new track because the destination track is locked."
            } else if !track.clips.isEmpty && track.channelCount < info.channelCount {
                resolvedTrackID = nil
                destinationNotice = "Added a new track to keep every audio channel and preserve the existing mix."
            }
        }
        var destination = resolvedTrackID
        var newTrack = Track.audio(name: name, channels: min(max(info.channelCount, 1), 8), color: .automatic(index: project.tracks.count))
        settings.prefs.applyNewTrackDefaults(to: &newTrack)
        if destination == nil { destination = newTrack.id }
        guard let tid = destination else { return .failed }
        let base = project
        let rate = targetRate ?? info.sampleRate
        let clipID = UUID()
        let isNewTrack = resolvedTrackID == nil
        let store = store.blocks
        let live = LiveImportState()
        let task = Task.detached(priority: .userInitiated) {
            try await AudioImport.importAudio(from: url, store: store, targetSampleRate: targetRate) { p in
                live.update(p)
            }
        }
        hud.cancel = { [weak self] in
            task.cancel()
            MainActor.assumeIsolated { self?.importBatchCancelled = true }
        }
        // Poll progress on the main actor to animate the growing clip (≈ 12 Hz).
        let poller = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                // A wake-up after the import committed must not write a stale preview over it.
                guard !Task.isCancelled else { break }
                guard let p = live.latest() else { continue }
                hud.fraction = p.fraction
                guard let first = p.partialChannels.first, first.length > 0 else { continue }
                self.store.preview { proj, _ in
                    proj = base
                    if isNewTrack { proj.tracks.append(newTrack) }
                    guard let ti = proj.trackIndex(id: tid) else { return }
                    Self.preserveImportedChannels(in: &proj.tracks[ti], channelCount: info.channelCount)
                    let channels = p.partialChannels.count == proj.tracks[ti].channelCount ? p.partialChannels : Array(repeating: first, count: proj.tracks[ti].channelCount)
                    proj.tracks[ti].clips.append(Clip(id: clipID, name: name, start: time, sampleRate: rate, channels: channels))
                }
            }
        }
        defer { poller.cancel() }
        do {
            let imported = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            poller.cancel()
            self.store.cancelPreview()
            edit("Import \(name)") { p, s in
                if isNewTrack { p.tracks.append(newTrack) }
                // The destination was removed while the file was read: the audio goes on a new track instead.
                if p.trackIndex(id: tid) == nil { p.tracks.append(newTrack) }
                guard let ti = p.trackIndex(id: tid) ?? p.trackIndex(id: newTrack.id) else { return }
                Self.preserveImportedChannels(in: &p.tracks[ti], channelCount: imported.channels.count)
                let clip = Clip(id: clipID, name: name, start: time, sampleRate: imported.sampleRate, channels: imported.channels)
                Edit.place([clip], in: &p, trackIndex: ti, at: time, insert: !isNewTrack && settings.prefs.behaviors.edit.pasteInserts)
                // Tags come along only when a file is opened as a new project, never for Add Audio (S-05).
                if adoptMetadata && p.metadata.isEmpty { p.metadata = imported.info.metadata }
                if !imported.info.chapters.isEmpty {
                    _ = Edit.addLabels(&p, imported.info.chapters.map { ($0.start, $0.end, $0.title) }, offset: time, trackName: "Chapters")
                }
                // The playhead at the start of the new clip, with no range selected, so the next edit doesn't
                // cover the whole file (S-28).
                s.setCursor(time)
                s.clipIDs = []
                s.labelIDs = []
                s.trackIDs = [p.tracks[ti].id]
            }
            setPlayhead(time, reveal: false)
            if project.duration <= Double(imported.frameCount) / imported.sampleRate + time + 0.01 && project.tracks.count <= 2 { fitToWidth() }
            if let destinationNotice { toast(destinationNotice) }
            return .imported((tid, imported.frameCount, imported.sampleRate))
        } catch is CancellationError {
            self.store.cancelPreview()
            toast("Import canceled.")
            return .cancelled
        } catch {
            self.store.cancelPreview()
            present(error)
        }
        return .failed
    }

    /// An empty destination takes the file's channel count, wider or narrower (A-14). A populated destination
    /// only widens; one with fewer channels than the file is handled by creating a new track above.
    static func preserveImportedChannels(in track: inout Track, channelCount: Int) {
        let count = track.clips.isEmpty ? min(max(channelCount, 1), 8) : min(max(channelCount, track.channelCount), 8)
        guard count != track.channelCount else { return }
        track.channelCount = count
        track.inputChannels = Array(0..<count)
        track.clips = track.clips.map { $0.withChannelCount(count) }
    }

    public func importLabels(_ url: URL) {
        do {
            let parsed = try LabelFile.read(from: url)
            edit("Import Markers") { p, s in
                let id = Edit.addLabels(&p, parsed.map { ($0.start, $0.end, $0.text) }, offset: 0, trackName: url.deletingPathExtension().lastPathComponent)
                s.trackIDs = [id]
            }
            toast("Imported \(parsed.count) markers.", style: .success)
        } catch { present(error) }
    }

    public func importAudacityProject(_ url: URL) {
        let store = store.blocks
        Task { @MainActor in
            do {
                let imported = try await runWithProgress("Importing Audacity project") { _ in
                    try AudacityProjectImport.importAUP3(from: url, store: store)
                }
                edit("Import Audacity Project") { p, _ in
                    if p.tracks.allSatisfy({ $0.clips.isEmpty && $0.labels.isEmpty }) {
                        p.tracks = imported.tracks
                        p.sampleRate = imported.sampleRate
                        p.tempo = imported.tempo
                        p.timeSignature = imported.timeSignature
                        p.metadata = imported.metadata
                    } else {
                        p.tracks += imported.tracks
                    }
                }
                fitToWidth()
            } catch is CancellationError {
                hints.show("Import canceled.")
            } catch { present(error) }
        }
    }

    /// Reads and parses off the main thread behind the progress capsule (S-27).
    public func importSampleData(_ url: URL) {
        let store = store.blocks
        let name = url.deletingPathExtension().lastPathComponent
        Task { @MainActor in
            do {
                let seqs = try await runWithProgress("Importing \(url.lastPathComponent)") { _ -> [SampleSequence] in
                    let text = try String(contentsOf: url, encoding: .utf8)
                    let channels = try SampleDataImport.parse(text)
                    try Task.checkCancellation()
                    guard let first = channels.first, !first.isEmpty else { return [] }
                    return try channels.map { try store.writeSequence($0) }
                }
                guard !seqs.isEmpty else {
                    toast("“\(url.lastPathComponent)” has no sample values Sonique can read.", style: .warning)
                    return
                }
                edit("Import Sample Data") { p, s in
                    var t = Track.audio(name: name, channels: seqs.count, color: .automatic(index: p.tracks.count))
                    t.clips = [Clip(name: name, start: s.start, sampleRate: p.sampleRate, channels: seqs)]
                    p.tracks.append(t)
                    s.trackIDs = [t.id]
                }
            } catch is CancellationError {
                hints.show("Import canceled.")
            } catch { present(error) }
        }
    }

    /// File ▸ Import panels.
    public func showImportPanel(kind: ImportKind) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = kind == .audio
        switch kind {
        case .audio:
            panel.allowedContentTypes = AudioImport.supportedContentTypes
            panel.message = String(localized: "Choose audio files to import.")
        case .labels:
            panel.allowedContentTypes = [.plainText]
        case .raw, .sampleData:
            panel.allowedContentTypes = [.data, .plainText, .commaSeparatedText]
        case .audacityProject:
            panel.allowedContentTypes = [UTType(filenameExtension: "aup3") ?? .data, UTType(filenameExtension: "aup4") ?? .data]
        }
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        switch kind {
        case .audio: importFiles(urls, at: selection.start, intoSelectedTrack: false)
        case .labels: urls.forEach(importLabels)
        case .raw: if let u = urls.first { sheet = .rawImport(u) }
        case .sampleData: urls.forEach(importSampleData)
        case .audacityProject: urls.forEach(importAudacityProject)
        }
    }

    /// Opening a non-project file (Finder, Dock, Services) into this fresh document.
    public func openExternalFile(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        if DocumentModel.audacityExtensions.contains(ext) {
            importAudacityProject(url)
        } else {
            // A fresh document opened for a file shouldn't keep the template's empty track.
            if project.tracks.count == 1, project.tracks[0].clips.isEmpty {
                store.updateWithoutUndo(marksDocument: false) { $0.tracks = [] }
            }
            importFiles([url], at: 0, intoSelectedTrack: false, adoptMetadata: true)
        }
    }

    /// Checks a file before a project is made for it (A-05). Returns the plain-words reason it can't be
    /// opened, or nil when Sonique can read it. Audacity projects and label files are accepted as they are.
    public static func openProblem(for url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        if audacityExtensions.contains(ext) || ext == ProjectPackage.fileExtension { return nil }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            _ = try AudioImport.probe(url)
            return nil
        } catch {
            return "This file isn't audio Sonique can read. Help ▸ Formats Sonique Opens lists what it can."
        }
    }

    /// Opening several audio files at once makes one project with all of them (A-04).
    public func openExternalFiles(_ urls: [URL]) {
        guard urls.count > 1 else {
            if let u = urls.first { openExternalFile(u) }
            return
        }
        if project.tracks.count == 1, project.tracks[0].clips.isEmpty {
            store.updateWithoutUndo(marksDocument: false) { $0.tracks = [] }
        }
        importFiles(urls, at: 0, intoSelectedTrack: false)
    }
}

/// Thread-safe holder for the latest import progress (written by the importer, read by the UI).
final class LiveImportState: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ImportProgress?

    func update(_ p: ImportProgress) {
        lock.lock()
        value = p
        lock.unlock()
    }

    func latest() -> ImportProgress? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
