import AppKit
import Foundation
import SoniqueAudio
import SoniqueCore
import SoniqueDSP
import SoniqueIO
import SwiftUI
import Testing
@testable import SoniqueUI

/// Phase 7 of the UX rebuild: sheets and long tasks (§1.10, S-07 to S-37, A-14, A-34).
@MainActor
@Suite(.serialized) struct SheetsRebuildTests {
    private func settings() -> AppSettings { AppSettings(defaults: UserDefaults(suiteName: "SoniqueSheets-\(UUID())") ?? .standard) }

    // MARK: The key rules

    /// Every sheet's primary and cancel keys follow the rules: the primary is one verb for the action,
    /// "Done" sheets are live with no Cancel, every other sheet has Cancel beside its primary, and "Save"
    /// only saves the project (S-11, S-12).
    @Test func everySheetFollowsTheKeyRules() throws {
        let doc = try ScreenshotRenderer.demoDocument(settings: settings())
        doc.select { _, s in s.setRange(31.2, 38.6) }
        SheetKeyLog.reset()
        SheetKeyLog.isRecording = true
        defer { SheetKeyLog.isRecording = false }
        let size = CGSize(width: 720, height: 800)
        var rendered = 0
        func render<V: View>(_ v: V) {
            _ = LayoutFitTests.measured(v.environment(\.noirSheetMaxHeight, 640), in: size)
            rendered += 1
        }
        for (_, sheet) in LayoutFitTests.allSheets() { render(DocumentSheetHost(model: doc, sheet: sheet)) }
        render(AddMacroStepSheet { _ in })
        let fx = try #require(EffectRegistry.descriptor(id: "sonique.compressor"))
        render(EffectSheetView(model: doc, descriptor: fx, mode: .editRack))
        let all = SheetKeyLog.entries
        #expect(Set(all.map(\.title)).count >= rendered - 3, "every sheet was built (\(Set(all.map(\.title))))")
        for k in all { #expect(k.violations.isEmpty, "\(k.title): \(k.violations)") }
        func keys(_ title: String) -> SheetKeys? { all.first { $0.title == title } }
        #expect(keys("Export Audio")?.primary == "Export…")
        #expect(keys("Export Multiple")?.primary == "Export…")
        #expect(keys("Share")?.primary == "Share…")
        #expect(keys("File Details")?.primary == "Apply")
        #expect(keys("Markers")?.isLive == true)
        #expect(all.contains { $0.title == "Compressor" && $0.isLive }, "a rack effect's sheet is live: Done, and Esc is Done")
    }

    /// Return presses the primary only when no field is being typed in; Esc in a live sheet means Done (S-09, S-11).
    @Test func returnAndEscRules() {
        #expect(NoirSheet<EmptyView, EmptyView>.returnShortcut(editingField: true) == nil)
        #expect(NoirSheet<EmptyView, EmptyView>.returnShortcut(editingField: false) == .defaultAction)
        #expect(SheetKeys(title: "x", primary: "Done", cancel: nil).isLive)
        #expect(!SheetKeys(title: "x", primary: "Apply", cancel: "Cancel").isLive)
        #expect(!SheetKeys(title: "x", primary: "Save", cancel: "Cancel").violations.isEmpty)
        #expect(!SheetKeys(title: "x", primary: "Done", cancel: "Cancel").violations.isEmpty)
    }

    // MARK: The effect path

    /// The two-way choice, "Apply to All Audio" with its warning, and analyzers ignoring locks (P-19, S-14, S-15).
    @Test func effectSheetSaysWhatItWillChange() throws {
        let d = try StopLosingWorkTests.twoTracks()
        let comp = try #require(EffectRegistry.descriptor(id: "sonique.compressor"))
        d.select { _, s in s.setCursor(0.5); s.trackIDs = [] }
        let none = EffectSheetView(model: d, descriptor: comp, mode: .apply)
        #expect(none.offersChoice)
        #expect(none.primaryTitle == "Apply to All Audio")
        #expect(none.allAudioWarning?.contains("Nothing is selected") == true)
        d.select { p, s in s.setRange(0.5, 1); s.trackIDs = [p.tracks[0].id] }
        let some = EffectSheetView(model: d, descriptor: comp, mode: .apply)
        #expect(some.primaryTitle == "Apply" && some.allAudioWarning == nil)
        #expect(EffectSheetView(model: d, descriptor: comp, mode: .addToRack).primaryTitle == "Add", "Keep adjustable adds it to Track Effects")
        if let analyzer = EffectRegistry.descriptors(kind: .analyzer).first(where: { !$0.requiresNoiseProfile && !$0.requiresSpectralSelection }) {
            d.setTrackFlag(d.project.tracks[0].id) { $0.isLocked = true }
            #expect(EffectSheetView(model: d, descriptor: analyzer, mode: .apply).disabledReason == nil, "analysis changes nothing, so locks don't matter")
        }
        #expect(comp.plainSummary == "Even out the difference between loud and quiet parts.")
    }

    /// Fade In and Fade Out are instant from the Effects picker too.
    @Test func fadesAreInstantFromThePicker() async throws {
        let d = try UIFixtures.document()
        d.select { p, s in s.setRange(0, 1); s.trackIDs = [p.tracks[0].id] }
        let steps = d.store.history.entries.count
        d.openEffect(id: "sonique.fadeIn")
        #expect(d.sheet == nil)
        try await UIFixtures.waitForIdle(d)
        #expect(d.store.history.entries.count == steps + 1)
    }

    // MARK: Export

    @Test func exportOpensOnTheLastPresetAndSaysWhyAScopeIsUnavailable() throws {
        let rate = 48_000.0
        let sharing = try #require(ExportPreset.sharing.settings(projectRate: rate))
        #expect(ExportPreset.matching(sharing, projectRate: rate) == .sharing)
        var custom = sharing
        custom.mp3Bitrate = 96
        #expect(ExportPreset.matching(custom, projectRate: rate) == .custom)
        let d = try StopLosingWorkTests.twoTracks()
        d.select { _, s in s.setCursor(0); s.trackIDs = [] }
        #expect(d.scopeUnavailableNote(.selection) == "nothing selected")
        #expect(d.scopeUnavailableNote(.tracks) == "no track selected")
        #expect(d.scopeUnavailableNote(.project) == nil)
        #expect(ExportMultipleSheet.filesCaption(1) == "1 FILE" && ExportMultipleSheet.filesCaption(3) == "3 FILES")
    }

    /// S-04: Export Multiple asks before replacing files, naming them.
    @Test func exportMultipleAsksBeforeReplacing() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sonique-replace-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(ExportMultipleSheet.replaceConfirmation(["01 - Intro.wav"], in: folder) == nil)
        try Data().write(to: folder.appending(path: "01 - Intro.wav"))
        try Data().write(to: folder.appending(path: "02 - Story.wav"))
        let one = try #require(ExportMultipleSheet.replaceConfirmation(["01 - Intro.wav", "03.wav"], in: folder))
        #expect(one.title.contains("“01 - Intro.wav”") && one.destructive)
        let two = try #require(ExportMultipleSheet.replaceConfirmation(["01 - Intro.wav", "02 - Story.wav"], in: folder))
        #expect(two.title.hasPrefix("Replace 2 files"))
    }

    /// Mute and Solo apply to a whole-project export like playback; with everything muted Export says why.
    @Test func exportHonorsMuteAndSolo() async throws {
        let d = try StopLosingWorkTests.twoTracks()
        let host = d.project.tracks[0].id, guest = d.project.tracks[1].id
        d.setTrackFlag(guest) { $0.isMuted = true }
        let url = FileManager.default.temporaryDirectory.appending(path: "sonique-mute-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        // Host is silent from 2 to 3 s; with Guest muted the export is silent there too.
        try ExportRunner.run(ExportJob(project: d.project, store: d.store.blocks, range: TimeRange(2.2, 2.8), trackIDs: nil,
                                       settings: ExportSettings.defaults(for: .wav), includeMasterEffects: false, normalize: false, trimSilence: false,
                                       metadata: ProjectMetadata(), chapters: [], url: url)) { _ in }
        let imported = try await AudioImport.importAudio(from: url, store: d.store.blocks, targetSampleRate: nil) { _ in }
        let samples = try SequenceReader(store: d.store.blocks, sequence: imported.channels[0]).readAll()
        #expect((samples.map { abs($0) }.max() ?? 1) < 0.001, "a muted track is not heard in the export")
        d.setTrackFlag(host) { $0.isMuted = true }
        #expect(d.exportUnavailableReason(for: .project)?.contains("No audible audio") == true)
    }

    /// S-17: a finished export leaves a result banner with Show in Finder.
    @Test func exportLeavesAResultBanner() async throws {
        let d = try UIFixtures.document()
        let url = FileManager.default.temporaryDirectory.appending(path: "sonique-banner-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let done = await d.performExport(ExportJob(project: d.project, store: d.store.blocks, range: nil, trackIDs: nil, settings: ExportSettings.defaults(for: .wav),
                                                   includeMasterEffects: false, normalize: false, trimSilence: false, metadata: ProjectMetadata(), chapters: [], url: url),
                                         revealAfter: false)
        #expect(done == url)
        let b = try #require(d.banners.last)
        #expect(b.style == .result && b.actionTitle == "Show in Finder" && b.message.contains(url.lastPathComponent))
        #expect(b.lifetime == nil, "a result stays until closed")
    }

    // MARK: Add Audio

    private func audioFile(channels: Int) throws -> URL {
        let src = try UIFixtures.document(seconds: 1)
        var s = ExportSettings.defaults(for: .wav)
        s.channelCount = channels
        let url = FileManager.default.temporaryDirectory.appending(path: "sonique-\(channels)ch-\(UUID()).wav")
        try ExportRunner.run(ExportJob(project: src.project, store: src.store.blocks, range: nil, trackIDs: nil, settings: s, includeMasterEffects: false,
                                       normalize: false, trimSilence: false, metadata: ProjectMetadata(), chapters: [], url: url)) { _ in }
        return url
    }

    /// A-14, S-28: in every template, a mono or a stereo file lands on the template's first empty track at 0:00,
    /// which takes the file's channel count and keeps its name and effects; the playhead is at the clip's start
    /// and no range is selected.
    @Test func addAudioUsesTheTemplatesPreparedTrack() async throws {
        let mono = try audioFile(channels: 1), stereo = try audioFile(channels: 2)
        defer { try? FileManager.default.removeItem(at: mono); try? FileManager.default.removeItem(at: stereo) }
        for template in ProjectTemplate.allCases {
            for (url, channels) in [(mono, 1), (stereo, 2)] {
                let project = template.makeProject(settings: Preferences())
                guard let first = project.audioTracks.first else { continue }
                let d = DocumentModel(store: ProjectStore(project: project, blocks: try BlockStore.temporary()), settings: settings(), startEngine: false)
                await d.importFiles([url], at: 7, intoSelectedTrack: false)?.value
                let landed = try #require(d.project.track(id: first.id), "\(template)")
                #expect(landed.clips.count == 1, "\(template) with \(channels) channels: audio on the template's track")
                #expect(landed.channelCount == channels && landed.name == first.name && landed.effects == first.effects, "\(template)")
                #expect(landed.clips.first?.start == 0, "an empty project starts at 0:00")
                #expect(d.project.audioTracks.count == project.audioTracks.count, "\(template): no extra track")
                #expect(d.selection.isCursor && d.playheadPosition == 0)
            }
        }
    }

    // MARK: Timer Record

    /// S-07: a waiting timer shows in the LCD's state word and Stop cancels it.
    @Test func stopCancelsAWaitingTimer() async throws {
        let d = try UIFixtures.document()
        d.recorder = SimulatedRecorder(blocks: d.store.blocks, project: { d.project }, duration: nil)
        d.startTimerRecording(at: Date().addingTimeInterval(30), duration: 60, after: .nothing)
        #expect(d.transportStateWord.hasPrefix("TIMER · STARTS"))
        d.stop()
        #expect(d.timerStateWord == nil && d.transportStateWord == "STOPPED")
        try await Task.sleep(for: .milliseconds(100))
        #expect(!d.recorder.isRecording)
    }

    /// S-07: the timer starts and stops a take through the recorder; stopping early drops the planned stop, so a
    /// later take is not cut short.
    @Test func timerRecordsATakeAndAnEarlyStopCancelsThePlannedStop() async throws {
        let d = try UIFixtures.document()
        d.recorder = SimulatedRecorder(blocks: d.store.blocks, project: { d.project }, duration: nil)
        let clips = d.project.audioTracks.flatMap(\.clips).count
        d.startTimerRecording(at: Date().addingTimeInterval(0.2), duration: 0.4, after: .nothing)
        try await waitUntil { d.recorder.isRecording }
        try await waitUntil { !d.recorder.isRecording }
        #expect(d.project.audioTracks.flatMap(\.clips).count == clips + 1, "the timed take was kept")
        // Early stop.
        d.startTimerRecording(at: Date(), duration: 0.6, after: .nothing)
        try await waitUntil { d.recorder.isRecording }
        d.stop()
        #expect(!d.recorder.isRecording && d.timerRecordTask == nil)
        d.record()
        try await waitUntil { d.recorder.isRecording }
        try await Task.sleep(for: .milliseconds(800))
        #expect(d.recorder.isRecording, "the cancelled timer must not stop a later take")
        d.stop()
    }

    private func waitUntil(_ cond: () -> Bool, timeout: Double = 5) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !cond() && Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(cond(), "timed out")
    }

    // MARK: Silences

    /// S-26: the scan runs behind the progress capsule and reports what it found, as one undo step.
    @Test func splitAtSilencesReportsWhatItFound() async throws {
        let d = try UIFixtures.document(seconds: 1)
        let rate = d.project.sampleRate
        let tone = (0..<Int(rate)).map { 0.3 * Float(sin(2 * .pi * 300 * Double($0) / rate)) }
        let samples = tone + [Float](repeating: 0, count: Int(rate)) + tone
        let seq = try d.store.blocks.writeSequence(samples)
        d.edit("Setup") { p, _ in p.tracks[0].clips = [Clip(name: "Talk", start: 0, sampleRate: rate, channels: [seq])] }
        d.select { p, s in s.setCursor(0); s.trackIDs = [p.tracks[0].id] }
        let steps = d.store.history.entries.count
        await d.splitAtSilences(thresholdDB: -40, minDuration: 0.5, detach: false).value
        #expect(d.project.tracks[0].clips.count == 2)
        #expect(d.store.history.entries.count == steps + 1)
        #expect(d.silenceTargetDescription.contains("Tone") || d.silenceTargetDescription.contains("whole track"))
    }

    // MARK: Home ▸ New Recording

    /// A-34: New Recording shows Audio Setup with Start Recording instead of recording at once.
    @Test func newRecordingOpensAudioSetupFirst() async throws {
        let blocks = try BlockStore.temporary()
        let d = DocumentModel(store: ProjectStore(project: ProjectTemplate.voiceOver.makeProject(settings: Preferences()), blocks: blocks), settings: settings(), startEngine: false)
        d.recorder = SimulatedRecorder(blocks: blocks, project: { d.project }, duration: nil)
        d.newRecording()
        #expect(d.showAudioSetup && d.audioSetupOffersRecord && !d.recorder.isRecording)
        #expect(d.recordTargetName == d.project.audioTracks.first?.name)
        d.startRecordingFromSetup()
        try await waitUntil { d.recorder.isRecording }
        #expect(!d.showAudioSetup)
        d.stop()
        #expect(DevicePicker.systemDefaultTitle([], output: true) == "System Default")
    }
}
