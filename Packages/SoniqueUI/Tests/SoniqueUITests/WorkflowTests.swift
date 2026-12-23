import AppKit
import SoniqueCore
import SoniqueDSP
import SoniqueIO
import Testing
@testable import SoniqueUI

@MainActor
@Suite(.serialized) struct WorkflowTests {
    @Test func newRecordingMatchesMicrophoneChannels() {
        #expect(DocumentModel.recordingChannelCount(preferred: 2, available: 1) == 1)
        #expect(DocumentModel.recordingChannelCount(preferred: 2, available: 2) == 2)
        #expect(DocumentModel.recordingChannelCount(preferred: 1, available: 8) == 1)
        #expect(DocumentModel.recordingChannelCount(preferred: 2, available: nil) == 2)
    }

    @Test func emptyTemplatesKeepGettingStartedVisible() throws {
        let d = try UIFixtures.document()
        for template in ProjectTemplate.allCases {
            let project = template.makeProject(settings: d.settings.prefs)
            d.replaceProject(store: ProjectStore(project: project, blocks: d.store.blocks))
            #expect(d.showsGettingStarted)
            #expect(!d.canSplitAudio)
            #expect(d.exportUnavailableReason(for: .project) != nil)
        }
        #expect(ProjectTemplate.empty.makeProject(settings: d.settings.prefs).tracks.isEmpty)
    }

    @Test func selectionToolNeverDrawsAtSampleZoom() throws {
        let d = try UIFixtures.document()
        d.timeline.moveClipsByDefault = false
        d.timeline.pointsPerSecond = 200_000
        let lane = LaneInteractionView(model: d)
        let track = d.project.tracks[0], clip = track.clips[0]
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                   windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        lane.baseProject = d.project
        lane.mouseDownSelectionTool(CGPoint(x: 100, y: 50), hit: .clipBody(track.id, clip.id, spectrogram: false, channel: 0), event: event)
        // A press waits for a click or a 4 pt drag (T-06); a drag then selects, it never draws.
        guard case .pending = lane.drag else { Issue.record("Selection must remain selection at sample zoom"); return }
        lane.continueDrag(to: CGPoint(x: 140, y: 50), event: event)
        guard case .selecting = lane.drag else { Issue.record("A drag on the waveform selects"); return }
        #expect(d.project.tracks[0].clips[0] == clip)
        #expect(!d.store.canUndo)
    }

    @Test func clearingSelectionClearsClipsLabelsAndFrequencies() throws {
        let d = try UIFixtures.document()
        d.select { p, s in
            s.setRange(0.2, 0.6)
            s.trackIDs = [p.tracks[0].id]
            s.clipIDs = [p.tracks[0].clips[0].id]
            s.labelIDs = [UUID()]
            s.lowHz = 200; s.highHz = 400
        }
        d.clearAudioSelection()
        #expect(d.selection.isCursor && d.selection.start == 0.2)
        #expect(d.selection.clipIDs.isEmpty && d.selection.labelIDs.isEmpty && !d.selection.hasSpectral)
        #expect(d.selection.trackIDs == [d.project.tracks[0].id])
    }

    @Test func labelSelectionDoesNotApplyEffectsToAllAudio() throws {
        let d = try UIFixtures.document()
        let labels = Track.labels(name: "Chapters")
        d.edit("Labels") { p, s in p.tracks.append(labels); s.trackIDs = [labels.id]; s.setRange(0, 1) }
        #expect(d.effectTargetTracks.isEmpty)
        #expect(d.effectAudioUnavailableReason != nil)
        #expect(d.exportUnavailableReason(for: .selection) != nil)
        #expect(!d.canSplitAudio)
    }

    @Test func choosingParameterlessEffectOpensPreviewWithoutEditing() throws {
        let d = try UIFixtures.document()
        d.selectAll()
        let original = d.project
        // Fade In and Fade Out are instant everywhere (§1.10); any other effect without settings opens its sheet.
        let fx = try #require(EffectRegistry.descriptors(kind: .effect).first { $0.params.isEmpty && !$0.isInstant })
        d.openEffect(id: fx.id)
        guard case let .effect(id, mode) = d.sheet else { Issue.record("Effect chooser must open a reviewable sheet"); return }
        #expect(id == fx.id && mode == .apply)
        #expect(d.project == original)
        #expect(!d.store.canUndo)
    }

    @Test func splitAndTrimHaveUsefulSelectionRequirements() throws {
        let d = try UIFixtures.document()
        d.select { p, s in s.trackIDs = [p.tracks[0].id]; s.setCursor(0) }
        #expect(!d.canSplitAudio && !d.selectedAudioRangeHasContent)
        d.moveCursor(to: 0.5)
        #expect(d.canSplitAudio && !d.selectedAudioRangeHasContent)
        d.select { _, s in s.setRange(0.3, 0.7) }
        #expect(d.selectedAudioRangeHasContent)
        let original = d.project
        d.trimToSelection()
        #expect(abs(d.project.tracks[0].clips[0].duration - 0.4) < 0.0001)
        d.store.undo()
        #expect(d.project == original)
        d.select { _, s in s.setRange(10, 12) }
        #expect(!d.selectedAudioRangeHasContent)
    }

    @Test func selectedExportUsesOnlySelectedTracksAndTime() async throws {
        let d = try UIFixtures.document(seconds: 2, amplitude: 0.1)
        var other = Track.audio(name: "Other track", channels: 1)
        let loud = try d.store.blocks.writeSequence([Float](repeating: 0.8, count: 192_000))
        other.clips = [Clip(name: "Loud", start: 0, sampleRate: 48_000, channels: [loud])]
        d.edit("Add other track") { p, s in p.tracks.append(other); s.trackIDs = [p.tracks[0].id]; s.setRange(0.25, 0.75) }
        #expect(d.exportTrackIDs(for: .selection) == [d.project.tracks[0].id])
        #expect(d.exportTrackIDs(for: .project) == nil)
        #expect(d.exportRange(for: .tracks)?.end == 2)
        #expect(d.exportRange(for: .project)?.end == 4)
        let url = FileManager.default.temporaryDirectory.appending(path: "Sonique-selection-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let settings = try #require(ExportPreset.quality.settings(projectRate: 48_000))
        let job = ExportJob(project: d.project, store: d.store.blocks, range: d.exportRange(for: .selection),
                            trackIDs: d.exportTrackIDs(for: .selection), settings: settings, includeMasterEffects: true,
                            normalize: false, trimSilence: false, metadata: .init(), chapters: [], url: url)
        try ExportRunner.run(job) { _ in }
        let info = try AudioImport.probe(url)
        #expect(abs(info.duration - 0.5) < 0.001)
        let imported = try await AudioImport.importAudio(from: url, store: d.store.blocks, targetSampleRate: nil) { _ in }
        #expect(imported.channels.count == 2)
        let samples = try SequenceReader(store: d.store.blocks, sequence: imported.channels[0]).readAll()
        #expect((samples.map { abs($0) }.max() ?? 0) < 0.15)
    }

    @Test func exportExplainsMutedAndSoloedTracks() throws {
        let d = try UIFixtures.document()
        d.selectAll()
        #expect(d.exportUnavailableReason(for: .selection) == nil)
        d.edit("Mute") { p, _ in p.tracks[0].isMuted = true }
        #expect(d.exportUnavailableReason(for: .project)?.contains("Mute") == true)
        d.store.undo()
        d.select { _, s in s.setRange(5, 6) }
        #expect(d.exportUnavailableReason(for: .selection) != nil)
    }

    @Test func locksProtectEditingAndRecordingWithoutPreventingExport() throws {
        let d = try UIFixtures.document()
        d.selectAll()
        d.edit("Lock track") { p, _ in p.tracks[0].isLocked = true }
        #expect(!d.canSplitAudio && !d.selectedAudioRangeHasContent)
        #expect(d.effectAudioUnavailableReason != nil)
        #expect(d.recordTargets.isEmpty)
        #expect(d.effectPreviewTrack == nil)
        #expect(d.exportUnavailableReason(for: .selection) == nil)
        d.edit("Unlock track and lock clip") { p, s in
            p.tracks[0].isLocked = false
            p.tracks[0].clips[0].isLocked = true
            s.clipIDs = [p.tracks[0].clips[0].id]
            s.setCursor(0)
        }
        let clip = d.project.tracks[0].clips[0]
        d.deleteSelectedClips()
        #expect(d.project.tracks[0].clips == [clip])
    }

    @Test func presetsProduceSupportedFilesAtHighProjectRates() throws {
        for rate in [44_100.0, 48_000, 96_000, 192_000] {
            for preset in [ExportPreset.quality, .sharing, .voice] {
                let s = try #require(preset.settings(projectRate: rate))
                #expect(s.format.supportedSampleRates.isEmpty || s.format.supportedSampleRates.contains(s.sampleRate))
                #expect(s.channelCount == (preset == .voice ? 1 : 2))
            }
        }
    }

    @Test func importingIntoATemplateReusesItsEmptyTrack() async throws {
        let source = try UIFixtures.document(seconds: 0.1)
        let url = try makeAudioFile(source, channels: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let project = ProjectTemplate.voiceOver.makeProject(settings: source.settings.prefs)
        let d = DocumentModel(store: ProjectStore(project: project, blocks: try BlockStore.temporary()), settings: source.settings, startEngine: false)
        let track = d.project.tracks[0]
        await d.importFiles([url], at: 0, intoSelectedTrack: false)?.value
        #expect(d.project.audioTracks.count == 1)
        #expect(d.project.tracks[0].id == track.id && d.project.tracks[0].effects == track.effects)
        #expect(!d.showsGettingStarted)
        d.store.undo()
        #expect(d.showsGettingStarted)
    }

    @Test func stereoImportKeepsRightChannelOnAMonoDestination() async throws {
        let d = try UIFixtures.document(seconds: 0.1)
        let source = try UIFixtures.document(seconds: 0.1)
        let right = try source.store.blocks.writeSequence([Float](repeating: 0.6, count: 4800))
        source.edit("Stereo") { p, _ in
            p.tracks[0].channelCount = 2
            p.tracks[0].clips[0].channels = [.silence(length: 4800), right]
        }
        let url = try makeAudioFile(source, channels: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        d.selectAll()
        let originalTrack = d.project.tracks[0]
        await d.importFiles([url], at: 0.1, intoSelectedTrack: true)?.value
        #expect(d.project.audioTracks.count == 2)
        #expect(d.project.tracks[0] == originalTrack)
        #expect(d.project.tracks[1].channelCount == 2)
        let clip = try #require(d.project.tracks[1].clips.last)
        let samples = try SequenceReader(store: d.store.blocks, sequence: clip.channels[1]).readAll()
        #expect((samples.max() ?? 0) > 0.4)
        d.store.undo()
        #expect(d.project.tracks[0].channelCount == 1)
    }

    private func makeAudioFile(_ d: DocumentModel, channels: Int) throws -> URL {
        var settings = ExportSettings.defaults(for: .wav)
        settings.sampleRate = 48_000; settings.channelCount = channels
        let url = FileManager.default.temporaryDirectory.appending(path: "Sonique-import-\(UUID()).wav")
        try ExportRunner.run(ExportJob(project: d.project, store: d.store.blocks, range: nil, trackIDs: nil,
            settings: settings, includeMasterEffects: true, normalize: false, trimSilence: false,
            metadata: .init(), chapters: [], url: url)) { _ in }
        return url
    }
}
