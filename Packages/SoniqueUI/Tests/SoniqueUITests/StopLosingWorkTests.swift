import AppKit
import Foundation
import SoniqueCore
import SoniqueDSP
import SoniqueIO
import Testing
@testable import SoniqueUI

/// Phase 1 of the UX rebuild: every finding that loses work or blocks a task has a regression test here.
@MainActor
@Suite(.serialized) struct StopLosingWorkTests {
    // MARK: Fixtures

    /// Host (0–2 s and 3–4 s) and Guest (0–4 s), tone audio.
    static func twoTracks() throws -> DocumentModel {
        let d = try UIFixtures.document(seconds: 2)
        let rate = d.project.sampleRate
        let sine = (0..<Int(rate)).map { 0.2 * Float(sin(2 * .pi * 330 * Double($0) / rate)) }
        let seq = try d.store.blocks.writeSequence(sine)
        let long = try d.store.blocks.writeSequence((0..<Int(4 * rate)).map { 0.1 * Float(sin(2 * .pi * 110 * Double($0) / rate)) })
        d.edit("Setup") { p, _ in
            p.tracks[0].name = "Host"
            p.tracks[0].clips.append(Clip(name: "Late", start: 3, sampleRate: rate, channels: [seq]))
            var guest = Track.audio(name: "Guest", channels: 1)
            guest.clips = [Clip(name: "Guest", start: 0, sampleRate: rate, channels: [long])]
            p.tracks.append(guest)
        }
        return d
    }

    static func event(_ type: NSEvent.EventType = .leftMouseDown, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                        eventNumber: 1, clickCount: clicks, pressure: 1))
    }

    static func lane(_ d: DocumentModel) -> LaneInteractionView {
        let lane = LaneInteractionView(model: d)
        lane.frame = CGRect(x: 0, y: 0, width: 1000, height: 400)
        return lane
    }

    // MARK: T-01, T-02: object selections never delete a time range

    @Test func deletingTwoSelectedClipsKeepsTheAudioBetweenThem() throws {
        let d = try Self.twoTracks()
        let host = d.project.tracks[0], guest = d.project.tracks[1]
        let lane = Self.lane(d)
        // ⌘-click the title of the first Host clip and the Guest clip.
        lane.selectClip(host.clips[0].id, track: host.id, extend: false)
        lane.selectClip(guest.clips[0].id, track: guest.id, extend: true)
        #expect(d.selection.clipIDs.count == 2)
        d.deleteSelection()
        // Only the two clips went; the Host clip at 3 s that was never selected is still there.
        #expect(d.project.tracks[0].clips.map(\.name) == ["Late"])
        #expect(d.project.tracks[0].clips[0].start == 3)
        #expect(d.project.tracks[1].clips.isEmpty)
        #expect(d.store.history.currentEntry.name == "Delete")
    }

    @Test func cutAndCopyOfSelectedClipsTakeOnlyThoseClips() throws {
        let d = try Self.twoTracks()
        let host = d.project.tracks[0]
        d.select { _, s in s.setRange(0, 4); s.trackIDs = [host.id]; s.clipIDs = [host.clips[1].id] }
        d.copy()
        let c = try #require(ClipboardService.shared.content)
        #expect(c.items.count == 1 && c.items[0].clips.count == 1)
        #expect(abs(c.duration - 1) < 1e-6)
        d.cut()
        #expect(d.project.tracks[0].clips.count == 1)
        #expect(d.project.tracks[0].clips[0].start == 0)
    }

    @Test func deletingARangeLabelKeepsTheAudioUnderIt() throws {
        let d = try Self.twoTracks()
        var chapters = Track.labels(name: "Chapters")
        chapters.labels = [Label(start: 0.5, end: 1.5, text: "Intro")]
        d.edit("Labels") { p, _ in p.tracks.append(chapters) }
        let before = d.project.tracks.filter { $0.kind == .audio }
        // Host is already selected; clicking the chapter adds the label to the selection.
        d.select { p, s in s.trackIDs = [p.tracks[0].id] }
        let lane = Self.lane(d)
        let label = d.project.tracks[2].labels[0]
        lane.mouseDownSelectionTool(CGPoint(x: 100, y: 300), hit: .label(d.project.tracks[2].id, label.id, part: .text), event: try Self.event())
        lane.endDrag(at: CGPoint(x: 100, y: 300), event: try Self.event(.leftMouseUp))
        lane.drag = .none
        #expect(d.selection.labelIDs == [label.id])
        d.deleteSelection()
        #expect(d.project.tracks.filter { $0.kind == .audio } == before)
        #expect(d.project.tracks[2].labels.isEmpty)
    }

    // MARK: T-04: the clip menu respects locks

    @Test func clipMenuOnALockedClipOffersNoChanges() throws {
        let d = try Self.twoTracks()
        let host = d.project.tracks[0]
        d.edit("Lock") { p, _ in p.tracks[0].clips[0].isLocked = true }
        let menu = NSMenu()
        Self.lane(d).clipMenu(menu, clipID: host.clips[0].id, trackID: host.id, at: 0.5)
        let all = menu.items + menu.items.compactMap(\.submenu).flatMap(\.items)
        for title in ["Delete Clip", "Duplicate Clip", "Render Clip", "Split Here", "Rename…", "Cut"] {
            let item = try #require(all.first { $0.title == title }, "\(title)")
            #expect(!item.isEnabled, "\(title) must be disabled on a locked clip")
        }
        // The context menu's edits go through the lock-aware core functions.
        var p = d.project
        Edit.deleteClips(&p, ids: [host.clips[0].id])
        _ = Edit.duplicateClips(&p, ids: [host.clips[0].id], pushLater: true)
        #expect(p.tracks[0].clips == d.project.tracks[0].clips)
    }

    // MARK: T-05: Trim tool

    @Test func trimToolClickNeverTrimsAndDragTrimsOnlyTheClipUnderIt() throws {
        let d = try Self.twoTracks()
        let host = d.project.tracks[0]
        let original = d.project
        d.timeline.pointsPerSecond = 100
        d.timeline.scrollTime = 0
        d.timeline.tool = .trim
        d.select { _, s in s.setRange(0.2, 0.4); s.trackIDs = [host.id] }
        let lane = Self.lane(d)
        // A plain click (no drag) with an old selection present changes nothing.
        let y = (lane.layout.lane(for: host.id)?.y ?? 0) + 40
        lane.mouseDown(with: try Self.event())
        lane.drag = .trimTool(anchorTime: 0.5, anchorLane: 0, anchorX: 50, moved: false)
        lane.continueDrag(to: CGPoint(x: 51, y: y), event: try Self.event(.leftMouseDragged))
        lane.endDrag(at: CGPoint(x: 51, y: y), event: try Self.event(.leftMouseUp))
        #expect(d.project == original)
        // A real drag over 0.5–1.5 s trims only the first Host clip; "Late" at 3 s stays whole.
        lane.drag = .trimTool(anchorTime: 0.5, anchorLane: 0, anchorX: 50, moved: false)
        lane.continueDrag(to: CGPoint(x: 150, y: y), event: try Self.event(.leftMouseDragged))
        lane.endDrag(at: CGPoint(x: 150, y: y), event: try Self.event(.leftMouseUp))
        let clips = d.project.tracks[0].clips.sorted { $0.start < $1.start }
        #expect(clips.count == 2)
        #expect(abs(clips[0].start - 0.5) < 0.02 && abs(clips[0].end - 1.5) < 0.02)
        #expect(clips[1].name == "Late" && clips[1].start == 3 && abs(clips[1].duration - 1) < 1e-6)
        #expect(d.project.tracks[1] == original.tracks[1])
    }

    // MARK: T-16

    @Test func firstClickOnABackgroundWindowDoesNotEdit() throws {
        let d = try Self.twoTracks()
        #expect(!Self.lane(d).acceptsFirstMouse(for: try Self.event()))
    }

    // MARK: C-01, C-02, A-06

    /// A render remembered from before the history was cleared points at deleted audio. Using it again made the
    /// clip silent and every later save fail.
    @Test func stretchingAgainAfterClearingHistoryStillHasItsAudio() async throws {
        let d = try Self.twoTracks()
        func stretch(_ ratio: Double) async throws {
            d.edit("Stretch") { p, _ in p.tracks[1].clips[0].stretch = ratio }
            d.scheduleClipRenders()
            let deadline = ContinuousClock.now + .seconds(20)
            while ratio != 1, !d.project.tracks[1].clips[0].hasValidCache(projectRate: d.project.sampleRate), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await stretch(1.5)
        #expect(d.project.tracks[1].clips[0].hasValidCache(projectRate: d.project.sampleRate))
        // Make the stretched state reachable from nowhere, then clear the history.
        d.edit("Drop") { p, _ in
            p.tracks[1].clips[0].stretch = 1
            p.tracks[1].clips[0].renderCache = nil
        }
        d.confirm = { _ in true }
        d.clearUndoHistory()
        try await stretch(1.5)
        let clip = d.project.tracks[1].clips[0]
        let cache = try #require(clip.renderCache)
        #expect(clip.hasValidCache(projectRate: d.project.sampleRate))
        #expect(cache.channels.flatMap(\.blockIDs).allSatisfy { d.store.blocks.contains($0) })
        let url = FileManager.default.temporaryDirectory.appending(path: "saved-\(UUID())")
        defer { try? FileManager.default.removeItem(at: url) }
        try d.store.blocks.export(d.project.blockIDs, toPackage: url)
    }

    @Test func clearUndoHistoryAsksFirst() throws {
        let d = try Self.twoTracks()
        #expect(d.store.canUndo)
        var asked: UserConfirmation?
        d.confirm = { c in asked = c; return false }
        AppController.shared.run("file.compact", document: d)
        #expect(asked?.action == "Clear History")
        #expect(d.store.canUndo, "Cancel keeps the history")
        d.confirm = { _ in true }
        d.clearUndoHistory()
        #expect(!d.store.canUndo)
        #expect(CommandRegistry.shared.command("file.compact")?.title == "Clear Undo History…")
    }

    @Test func resetConfigurationIsGoneFromMenusAndSearch() {
        #expect(CommandRegistry.shared.command("tools.resetConfiguration") == nil)
        var found = false
        func walk(_ nodes: [MenuNode]) {
            for n in nodes {
                if case let .command(id) = n, id.rawValue == "tools.resetConfiguration" { found = true }
                if case let .submenu(_, c) = n { walk(c) }
            }
        }
        for title in MainMenuBuilder.menuOrder { walk(MainMenuBuilder.builtIn(title)) }
        #expect(!found)
    }

    // MARK: C-03, S-01

    @Test func noEditCommandRunsUnderASheetATaskOrARecording() async throws {
        let d = try Self.twoTracks()
        d.selectAll()
        let ctx = AppController.shared.context(for: d)
        let edits = CommandRegistry.shared.ordered.filter { $0.commandClass == .edit }
        #expect(edits.count > 50)
        func enabledEdits() -> [String] { edits.filter { $0.availability(ctx).isEnabled }.map(\.id.rawValue) }

        d.sheet = .labelEditor
        #expect(enabledEdits().isEmpty)
        #expect(!(CommandRegistry.shared.command("transport.playStop")?.availability(ctx).isEnabled ?? true))
        d.sheet = nil

        d.hud = ProgressHUDState(title: "Applying Normalize")
        #expect(enabledEdits().isEmpty)
        let before = d.project
        #expect(!AppController.shared.run("edit.delete", document: d))
        #expect(d.project == before)
        // Only one long task at a time.
        await #expect(throws: TaskBusyError.self) { _ = try await d.runWithProgress("Second") { _ in 1 } }
        d.hud = nil

        let rec = SimulatedRecorder(blocks: d.store.blocks, project: { d.project })
        d.recorder = rec
        d.record()
        try await Task.sleep(for: .milliseconds(20))
        #expect(d.isRecording)
        #expect(enabledEdits().isEmpty)
        #expect(CommandRegistry.shared.command("transport.record")?.availability(ctx).isEnabled == true)
        #expect(CommandRegistry.shared.command("transport.playStop")?.availability(ctx).isEnabled == true)
        d.stop()
        #expect(!d.isRecording)
        #expect(!enabledEdits().isEmpty)
    }

    @Test func anEffectNeverWritesBackOverAClipThatChangedWhileItRan() async throws {
        let d = try Self.twoTracks()
        d.select { p, s in s.setRange(0, 1); s.trackIDs = [p.tracks[0].id] }
        var params = try #require(EffectRegistry.descriptor(id: "sonique.normalize")).defaultParameters
        params.set("peakLevel", -1.0)
        let task = d.applyEffect(id: "sonique.normalize", parameters: params)
        // Change the clip before the render can commit (the commit runs on the main actor after this).
        let id = d.project.tracks[0].clips[0].id
        try d.store.perform("Rename") { p, _ in Edit.updateClip(&p, id: id) { $0.name = "Changed" } }
        await task?.value
        #expect(d.project.tracks[0].clips[0].name == "Changed")
        #expect(d.store.history.currentEntry.name == "Rename")
    }

    // MARK: S-03

    @Test func cancelStopsTheWholeImport() async throws {
        let src = try UIFixtures.document(seconds: 30)
        var urls: [URL] = []
        for i in 0..<6 {
            let url = FileManager.default.temporaryDirectory.appending(path: "sonique-batch-\(i)-\(UUID()).wav")
            var s = ExportSettings.defaults(for: .wav)
            s.sampleRate = 48_000
            try ExportRunner.run(ExportJob(project: src.project, store: src.store.blocks, range: nil, trackIDs: nil, settings: s, includeMasterEffects: false,
                                           normalize: false, trimSilence: false, metadata: ProjectMetadata(), chapters: [], url: url)) { _ in }
            urls.append(url)
        }
        let d = try UIFixtures.document(seconds: 1)
        let task = d.importFiles(urls, at: 0, intoSelectedTrack: false)
        var spins = 0
        while d.hud == nil && spins < 2_000 { try await Task.sleep(for: .milliseconds(1)); spins += 1 }
        #expect(d.hud?.title.contains(" of 6: ") == true)
        d.hud?.cancel?()
        await task?.value
        // Under load the first files may finish before the cancel lands; what must never happen is that the
        // batch carries on to the end after Cancel.
        #expect(d.project.tracks.count < 7, "Cancel must stop the batch, not skip one file")
    }

    // MARK: S-04

    @Test func exportMultipleNamesAreUniqueAndExistingFilesAreFound() throws {
        let names = ExportMultipleSheet.uniqueFileNames(["Episode.mp3", "Episode.mp3", "episode.mp3", "Intro.mp3"])
        #expect(names == ["Episode.mp3", "Episode 2.mp3", "episode 3.mp3", "Intro.mp3"])
        let folder = FileManager.default.temporaryDirectory.appending(path: "sonique-multi-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appending(path: "Intro.mp3"))
        #expect(ExportMultipleSheet.existingNames(names, in: folder) == ["Intro.mp3"])
    }

    @Test func exportingOneTrackIgnoresMuteAndSolo() async throws {
        let d = try Self.twoTracks()
        d.setTrackFlag(d.project.tracks[1].id) { $0.isSoloed = true }
        let url = FileManager.default.temporaryDirectory.appending(path: "sonique-solo-\(UUID()).wav")
        var job = ExportJob(project: d.project, store: d.store.blocks, range: TimeRange(0, 2), trackIDs: [d.project.tracks[0].id],
                            settings: ExportSettings.defaults(for: .wav), includeMasterEffects: false, normalize: false, trimSilence: false,
                            metadata: ProjectMetadata(), chapters: [], url: url)
        job.respectMuteSolo = false
        try ExportRunner.run(job) { _ in }
        let imported = try await AudioImport.importAudio(from: url, store: d.store.blocks, targetSampleRate: nil) { _ in }
        let samples = try SequenceReader(store: d.store.blocks, sequence: imported.channels[0]).readAll()
        #expect((samples.map { abs($0) }.max() ?? 0) > 0.1, "Host must not be silent because Guest is soloed")
    }

    // MARK: S-05

    @Test func addAudioNeverTakesTheFilesTags() async throws {
        let src = try UIFixtures.document(seconds: 1)
        var meta = ProjectMetadata()
        meta.title = "Some Song"
        meta.artist = "A Band"
        let url = FileManager.default.temporaryDirectory.appending(path: "sonique-tags-\(UUID()).mp3")
        try ExportRunner.run(ExportJob(project: src.project, store: src.store.blocks, range: nil, trackIDs: nil, settings: ExportSettings.defaults(for: .mp3),
                                       includeMasterEffects: false, normalize: false, trimSilence: false, metadata: meta, chapters: [], url: url)) { _ in }
        #expect(try AudioImport.probe(url).metadata.title == "Some Song", "The fixture must carry tags")
        let direct = try await AudioImport.importAudio(from: url, store: src.store.blocks, targetSampleRate: nil) { _ in }
        #expect(direct.info.metadata.title == "Some Song", "direct import")
        let d = try UIFixtures.document(seconds: 1)
        await d.importFiles([url], at: 0, intoSelectedTrack: false)?.value
        #expect(d.project.metadata.title.isEmpty)
        let opened = try UIFixtures.document(seconds: 1)
        opened.openExternalFile(url)
        await opened.pendingImport?.value
        #expect(opened.project.metadata.title == "Some Song")
        // The import's progress poller never writes a stale preview over the finished import.
        #expect(!opened.store.isPreviewing && !d.store.isPreviewing)
    }

    // MARK: S-06

    @Test func aGeneratorReplacesExactlyTheSelection() async throws {
        let d = try Self.twoTracks()
        let host = d.project.tracks[0]
        d.select { _, s in s.setRange(0.5, 1); s.trackIDs = [host.id] }
        let tone = try #require(EffectRegistry.descriptor(id: "sonique.tone"))
        #expect(d.generatorPlacementDescription().hasPrefix("Replaces the selected"))
        await d.applyGenerator(tone, parameters: tone.defaultParameters, duration: 5)?.value
        let clips = d.project.tracks[0].clips.sorted { $0.start < $1.start }
        let generated = try #require(clips.first { $0.name == tone.name })
        #expect(abs(generated.duration - 0.5) < 1e-3)
        #expect(clips.contains { abs($0.start - 1) < 1e-6 }, "Audio after the selection stays")
        #expect(clips.contains { $0.name == "Late" && $0.start == 3 })
    }

    // MARK: P-22, S-08

    @Test func makePermanentIsOneUndoStepAndHonoursTheMix() async throws {
        let d = try Self.twoTracks()
        let host = d.project.tracks[0]
        let fx = try #require(EffectRegistry.descriptor(id: "sonique.amplify"))
        var e = EffectInstance(effectID: fx.id, parameters: fx.defaultParameters)
        e.wetDry = 0.5
        d.edit("Add Effect") { p, _ in p.tracks[0].effects = [e] }
        #expect(d.makePermanentUnavailableReason(e.id, in: .track(host.id)) != nil, "50% mix can't be made permanent")
        d.edit("Mix") { p, _ in p.tracks[0].effects[0].wetDry = 1 }
        #expect(d.makePermanentUnavailableReason(e.id, in: .track(host.id)) == nil)
        d.confirm = { _ in false }
        d.makeRackEffectPermanent(e.id, from: .track(host.id))
        #expect(d.project.tracks[0].effects.count == 1)
        d.confirm = { _ in true }
        let before = d.project
        d.makeRackEffectPermanent(e.id, from: .track(host.id))
        try await UIFixtures.waitForIdle(d)
        #expect(d.project.tracks[0].effects.isEmpty)
        #expect(d.project.tracks[0].clips != before.tracks[0].clips)
        d.store.undo()
        #expect(d.project == before, "One Undo brings back both the audio and the effect")
    }

    // MARK: A-01

    @Test func closingWhileRecordingKeepsTheTake() async throws {
        let d = try UIFixtures.document(seconds: 1)
        d.recorder = SimulatedRecorder(blocks: d.store.blocks, project: { d.project }, duration: 2)
        d.isEdited = false
        d.record()
        try await Task.sleep(for: .milliseconds(20))
        #expect(d.isRecording)
        #expect(d.prepareToClose())
        #expect(!d.isRecording)
        #expect(d.project.tracks.flatMap(\.clips).contains { abs($0.duration - 2) < 0.01 })
        #expect(d.isEdited)
        #expect(!d.prepareToClose(), "Nothing to stop the second time")
    }

    // MARK: A-02

    @Test func aRecordingLeftByACrashIsRecovered() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "sonique-working-\(UUID())")
        let folder = base.appending(path: UUID().uuidString)
        let old = try BlockStore(workingDirectory: folder)
        let rate = 48_000.0
        let seq = try old.writeSequence((0..<Int(rate * 3)).map { 0.2 * Float(sin(Double($0) / 20)) })
        let journal = RecordingJournal(sourceStart: 0, recordStart: 0.5, sampleRate: rate,
                                       takes: [.init(trackID: UUID(), name: "Voice", channels: [seq])], created: Date())
        let data = try JSONEncoder().encode(journal)
        #expect(try JSONDecoder().decode(RecordingJournal.self, from: data) == journal)
        try FileManager.default.createDirectory(at: folder.appending(path: "Recovery"), withIntermediateDirectories: true)
        try data.write(to: folder.appending(path: "Recovery/Recording-1.json"))
        let found = RecoverableRecording.scan(workingBase: base)
        #expect(found.count == 1)
        #expect(RecoverableRecording.scan(workingBase: base, excluding: [folder]).isEmpty, "Open documents' folders are skipped")
        #expect(abs(journal.duration - 2.5) < 1e-6)

        let d = try UIFixtures.document(seconds: 1)
        try d.recoverRecording(try #require(found.first))
        let t = try #require(d.project.tracks.last)
        #expect(t.name == "Voice")
        #expect(abs(t.clips[0].start - 0.5) < 1e-6 && abs(t.clips[0].duration - 2.5) < 1e-3)
        #expect(t.clips[0].blockIDs.allSatisfy { d.store.blocks.contains($0) })
    }

    // MARK: A-03

    @Test func revertResetsTheSaveStateAndTheView() throws {
        let d = try Self.twoTracks()
        var saved = d.project
        saved.viewState.pointsPerSecond = 321
        saved.viewState.timeFormat = .seconds
        d.timeline.pointsPerSecond = 50
        d.isEdited = true
        d.replaceProject(store: ProjectStore(project: saved, blocks: d.store.blocks))
        #expect(!d.isEdited)
        #expect(d.timeline.pointsPerSecond == 321)
        #expect(d.timeline.timeFormat == .seconds)
        #expect(d.project == saved)
    }

    // MARK: A-05

    @Test func aFileSonicCantReadIsRefusedBeforeAProjectIsMade() throws {
        let bad = FileManager.default.temporaryDirectory.appending(path: "sonique-bad-\(UUID()).wav")
        try Data("not audio at all".utf8).write(to: bad)
        #expect(DocumentModel.openProblem(for: bad) != nil)
        let src = try UIFixtures.document(seconds: 1)
        let good = FileManager.default.temporaryDirectory.appending(path: "sonique-good-\(UUID()).wav")
        try ExportRunner.run(ExportJob(project: src.project, store: src.store.blocks, range: nil, trackIDs: nil, settings: ExportSettings.defaults(for: .wav),
                                       includeMasterEffects: false, normalize: false, trimSilence: false, metadata: ProjectMetadata(), chapters: [], url: good)) { _ in }
        #expect(DocumentModel.openProblem(for: good) == nil)
    }
}
