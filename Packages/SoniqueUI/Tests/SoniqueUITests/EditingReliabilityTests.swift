import AppKit
import Foundation
import SoniqueAudio
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueUI

/// Regressions from the functional audit, plus complete editing workflow invariants.
@MainActor @Suite(.serialized) struct EditingReliabilityTests {
    func doc() throws -> DocumentModel {
        let d = try UIFixtures.document(seconds: 1)
        let seq = try d.store.blocks.writeSequence([Float](repeating: 0.25, count: 48_000))
        d.edit("Fixture") { p, s in
            p.tracks[0].clips = [Clip(name: "A", start: 0, sampleRate: 48_000, channels: [seq]),
                                 Clip(name: "B", start: 1, sampleRate: 48_000, channels: [seq])]
            s.trackIDs = [p.tracks[0].id]; s.setRange(0, 2)
        }
        return d
    }

    @Test func splitUsesLivePlayhead() throws {
        let d = try doc()
        let tr = SimulatedTransport(); d.transport = tr
        d.select { _, s in s.setCursor(0.2) }; d.setPlayhead(0.2)
        d.play(); tr.advance(by: 0.3)
        d.split()
        let ends = d.project.tracks[0].clips.map(\.end)
        #expect(ends.contains { abs($0 - 0.5) < 0.0001 })
    }

    @Test func clipSelectionUpdatesEffectTarget() throws {
        let d = try doc()
        var other = Track.audio(name: "Other", channels: 1)
        other.clips = [d.project.tracks[0].clips[0]]; other.clips[0].id = UUID()
        d.edit("Other") { p, s in p.tracks.append(other); s.setRange(0.1, 0.4); s.trackIDs = [p.tracks[0].id] }
        let lane = LaneInteractionView(model: d)
        lane.selectClip(other.clips[0].id, track: other.id, extend: false)
        #expect(d.effectTargetTracks.map(\.id) == [other.id])
        #expect(d.effectRange == TimeRange(0, 1))
    }

    @Test func lengthEffectProcessesEverySelectedClip() async throws {
        let d = try doc()
        await d.applyEffect(id: "sonique.changeSpeedAndPitch", parameters: EffectParameters(["specify": .number(1), "multiplier": .number(2)]))?.value
        let lengths = d.project.tracks[0].clips.map(\.duration)
        #expect(lengths.allSatisfy { abs($0 - 0.5) < 0.001 })
        #expect(abs(d.selection.duration - 1) < 0.001)
    }

    @Test func lengthEffectDoesNotMoveLockedClip() async throws {
        let d = try doc()
        d.edit("Lock B") { p, s in p.tracks[0].clips[1].isLocked = true; s.setRange(0, 1) }
        await d.applyEffect(id: "sonique.changeSpeedAndPitch", parameters: EffectParameters(["specify": .number(1), "multiplier": .number(2)]))?.value
        #expect(d.project.tracks[0].clips[1].start == 1)
    }

    @Test func fadeIsContinuousAcrossClipBoundary() async throws {
        let d = try doc()
        await d.applyEffect(id: "sonique.fadeIn", parameters: EffectParameters())?.value
        let seq = d.project.tracks[0].clips[1].channels[0]
        let data = try SequenceReader(store: d.store.blocks, sequence: seq).read(from: 480, count: 1)
        #expect(data[0] > 0.1)
    }

    @Test func pasteReplacementMovesLaterClipByNetLengthOnly() throws {
        let d = try doc()
        var p = d.project
        p.tracks[0].clips[1].start = 3
        var sel = Selection(start: 0.25, end: 0.75, trackIDs: [p.tracks[0].id])
        let c = try Edit.copy(p, sel, behavior: EditBehavior())
        try Edit.paste(&p, &sel, clipboard: c, behavior: EditBehavior())
        let late = try #require(p.tracks[0].clips.first { $0.name == "B" })
        #expect(late.start == 3)
    }

    @Test func insertPreservingSyncShiftsOtherTracksOnce() throws {
        let d = try doc()
        var p = d.project
        var other = Track.audio(name: "Other", channels: 1)
        other.clips = [p.tracks[0].clips[0]]; other.clips[0].id = UUID(); other.clips[0].start = 3
        p.tracks.append(other)
        let c = try Edit.copy(p, Selection(start: 0, end: 0.5, trackIDs: [p.tracks[0].id]), behavior: EditBehavior())
        var sel = Selection(start: 0, end: 0, trackIDs: [p.tracks[0].id])
        try Edit.insertPreservingSync(&p, &sel, clipboard: c, behavior: EditBehavior())
        #expect(p.tracks[1].clips[0].start == 3.5)
    }

    @Test func mixRetainsStereoPanFromMonoSources() async throws {
        let d = try doc()
        d.edit("Pan") { p, _ in p.tracks[0].pan = -1 }
        d.mixAndRender(toNewTrack: false)
        try await UIFixtures.waitForIdle(d)
        #expect(d.project.tracks[0].channelCount == 2)
    }

    @Test func monoConversionAcceptsMixedSourceChannels() async throws {
        let d = try doc()
        d.edit("Mixed sources") { p, _ in
            p.tracks[0].channelCount = 2
            p.tracks[0].clips[1] = p.tracks[0].clips[1].withChannelCount(2)
        }
        d.mixStereoToMono()
        try await UIFixtures.waitForIdle(d)
        #expect(d.project.tracks[0].channelCount == 1)
        #expect(d.project.tracks[0].clips.allSatisfy { $0.channelCount == 1 })
        for clip in d.project.tracks[0].clips {
            let data = try SequenceReader(store: d.store.blocks, sequence: clip.channels[0]).read(from: 100, count: 1)
            #expect(abs(data[0] - 0.25) < 0.001)
        }
        d.store.undo()
        #expect(d.project.tracks[0].channelCount == 2)
        #expect(d.project.tracks[0].clips.map(\.channelCount) == [1, 2])
    }

    @Test func mixDoesNotBakeMasterVolumeTwice() async throws {
        let d = try doc()
        d.edit("Stereo") { p, _ in
            p.tracks[0].channelCount = 2
            p.tracks[0].clips = p.tracks[0].clips.map { $0.withChannelCount(2) }
            p.masterGainDB = -6
        }
        d.mixAndRender(toNewTrack: false)
        try await UIFixtures.waitForIdle(d)
        let seq = d.project.tracks[0].clips[0].channels[0]
        let data = try SequenceReader(store: d.store.blocks, sequence: seq).read(from: 100, count: 1)
        #expect(abs(data[0] - 0.25) < 0.001)
    }

    @Test func clipboardSurvivesSourceDocumentClosing() async throws {
        let destination = try doc()
        func copyAndClose() throws {
            let src = try UIFixtures.document(seconds: 1, amplitude: 0.37)
            src.selectAll(); src.copy()
            src.documentWillClose()
            // This is the same working-folder cleanup performed by SoniqueDocument.close().
            try FileManager.default.removeItem(at: src.store.blocks.workingDirectory)
        }
        try copyAndClose()
        try await Task.sleep(for: .milliseconds(350))
        let copied = try #require(ClipboardService.shared.content)
        do {
            try destination.adoptClipboardBlocks(copied)
            let seq = try #require(copied.items.first?.clips.first?.channels.first)
            _ = try SequenceReader(store: destination.store.blocks, sequence: seq).read(from: 0, count: 1)
        } catch {
            Issue.record("Copied audio must remain pasteable after its source document closes: \(error)")
        }
    }

    @Test func makePermanentKeepsEffectOnLockedAudio() async throws {
        let d = try doc()
        d.addRackEffect("sonique.amplify", parameters: EffectParameters(["amplification": .number(-6)]), target: .track(d.project.tracks[0].id))
        let id = try #require(d.project.tracks[0].effects.first?.id)
        d.edit("Lock B") { p, _ in p.tracks[0].clips[1].isLocked = true }
        d.confirm = { _ in true }
        d.makeRackEffectPermanent(id, from: .track(d.project.tracks[0].id))
        try await UIFixtures.waitForIdle(d)
        #expect(d.project.tracks[0].effects.contains { $0.id == id })
    }

    @Test func makePermanentRejectsBypassedRack() throws {
        let d = try doc()
        d.addRackEffect("sonique.amplify", parameters: EffectParameters(["amplification": .number(-6)]), target: .track(d.project.tracks[0].id))
        let id = try #require(d.project.tracks[0].effects.first?.id)
        d.edit("Bypass") { p, _ in p.tracks[0].effectsBypassed = true }
        let reason = d.makePermanentUnavailableReason(id, in: .track(d.project.tracks[0].id))
        #expect(reason != nil)
    }

    @Test func recoveryCleanupPreservesOtherUnsavedTakes() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "Sonique-audit-recovery-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appending(path: "WorkingDocument")
        let store = try BlockStore(workingDirectory: folder)
        let recovery = folder.appending(path: "Recovery")
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
        for i in 0..<2 {
            let seq = try store.writeSequence([Float](repeating: Float(i + 1) * 0.1, count: 480))
            let journal = RecordingJournal(sourceStart: 0, recordStart: 0, sampleRate: 48_000,
                takes: [.init(trackID: UUID(), name: "Take \(i)", channels: [seq])], created: Date(timeIntervalSince1970: Double(i)))
            try JSONEncoder().encode(journal).write(to: recovery.appending(path: "\(i).json"))
        }
        let found = RecoverableRecording.scan(workingBase: base)
        #expect(found.count == 2)
        let first = try doc()
        try first.recoverRecording(found[0])
        // Resolve one journal without deleting other takes in the same folder.
        try found[0].resolve()
        let second = try doc()
        do { try second.recoverRecording(found[1]) }
        catch {
            Issue.record("Recovering the first take must not delete the second take: \(error)")
        }
    }

    @Test func normalizePreviewMatchesAppliedAudioAcrossClips() async throws {
        let d = try doc()
        let quiet = try d.store.blocks.writeSequence([Float](repeating: 0.1, count: 48_000))
        d.edit("Quiet A") { p, _ in p.tracks[0].clips[0].channels = [quiet] }
        let descriptor = try #require(EffectRegistry.descriptor(id: "sonique.normalize"))
        let params = EffectParameters(["removeDC": .number(0), "peakLevel": .number(-1)])
        let track = d.project.tracks[0]
        let reader = TrackTimelineReader(clips: track.clips, store: d.store.blocks, sampleRate: 48_000, channelCount: 1)
        let preview = try OfflineRenderer.renderPreview(descriptor: descriptor, parameters: params,
            source: .timeline(reader, startFrame: 0), frames: 96_000, sampleRate: 48_000,
            context: EffectContext(), store: d.store.blocks)
        await d.applyEffect(id: descriptor.id, parameters: params)?.value
        let actual = try SequenceReader(store: d.store.blocks, sequence: d.project.tracks[0].clips[0].channels[0]).read(from: 100, count: 1)
        #expect(abs(preview[0][100] - actual[0]) < 0.001)
    }
    @Test func saveAcknowledgesOnlyTheCapturedRevisionAndJournals() throws {
        let d = try doc()
        let first = d.store.blocks.workingDirectory.appending(path: "first.json")
        let second = d.store.blocks.workingDirectory.appending(path: "second.json")
        try Data().write(to: first); try Data().write(to: second)
        d.pendingJournals = [first]
        let checkpoint = d.saveCheckpoint()
        d.edit("Later change") { p, _ in p.tracks[0].gainDB = -3 }
        d.pendingJournals.append(second)
        d.didSave(checkpoint)
        #expect(d.isEdited)
        #expect(d.pendingJournals == [second])
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
        d.didSave(d.saveCheckpoint())
        #expect(!d.isEdited && d.pendingJournals.isEmpty)
    }

    @Test func ordinaryWaveformDragMovesBetweenTracksAndUndoRestoresIt() throws {
        let d = try doc()
        d.timeline.pointsPerSecond = 100
        d.timeline.visibleWidth = 1000
        var other = Track.audio(name: "Destination", channels: 2)
        other.height = 128
        d.edit("Destination") { p, _ in p.tracks.append(other) }
        let before = d.project
        let ptr = InteractionModelTests.Pointer(d)
        let id = d.project.tracks[0].clips[0].id
        ptr.drag(CGPoint(x: ptr.x(0.5), y: ptr.y(0)), CGPoint(x: ptr.x(0.5), y: ptr.y(1)))
        #expect(d.project.tracks[1].clips.contains { $0.id == id && $0.start == 0 && $0.channelCount == 1 })
        ptr.drag(CGPoint(x: ptr.x(0.5), y: ptr.y(1)), CGPoint(x: ptr.x(0.5), y: ptr.y(0)))
        #expect(d.project.tracks[0].clips.contains { $0.id == id && $0.channelCount == 1 })
        d.store.undo(); d.store.undo()
        #expect(d.project == before)
    }

    @Test func effectsOnlyTouchSelectedClipObjects() async throws {
        let d = try doc()
        let original = d.project.tracks[0].clips[1]
        d.select { p, s in s.clipIDs = [p.tracks[0].clips[0].id]; s.setRange(0, 2) }
        await d.applyEffect(id: "sonique.amplify", parameters: EffectParameters(["amplification": .number(-6)]))?.value
        #expect(d.project.tracks[0].clips[1] == original)
    }

    @Test func rackAuditionDoesNotApplyTheEffectTwice() async throws {
        let d = try doc()
        let target = RackTarget.track(d.project.tracks[0].id)
        let descriptor = try #require(EffectRegistry.descriptor(id: "sonique.amplify"))
        let parameters = EffectParameters(["amplification": .number(-6)])
        d.addRackEffect(descriptor.id, parameters: parameters, target: target)
        let id = try #require(d.project.tracks[0].effects.first?.id)
        let preview = try await d.renderedEffectPreview(descriptor, parameters: parameters, bypass: false,
                                                        rackTarget: target, rackEffectID: id)
        var actual = [[Float]](repeating: [], count: 2)
        try MixdownRenderer(project: d.project, store: d.store.blocks,
            options: MixdownOptions(range: TimeRange(0, 2)), effectFactory: SoniqueEffects.factory).render { chunk in
                for c in actual.indices { actual[c].append(contentsOf: chunk[c]) }
            }
        #expect(preview == actual)
        let original = try await d.renderedEffectPreview(descriptor, parameters: parameters, bypass: true,
                                                         rackTarget: target, rackEffectID: id)
        #expect(original[0][100] > preview[0][100] * 1.9)
        #expect(d.project.tracks[0].effects.first?.isEnabled == true)
    }

    @Test func auditionMatchesAppliedMixWithGainEnvelopeAndMaster() async throws {
        let d = try doc()
        d.edit("Levels") { p, _ in
            p.tracks[0].clips[0].gainDB = -3
            p.tracks[0].gainDB = -4
            p.tracks[0].pan = -0.4
            p.masterGainDB = -6
        }
        let descriptor = try #require(EffectRegistry.descriptor(id: "sonique.normalize"))
        let parameters = EffectParameters(["removeDC": .number(0), "peakLevel": .number(-1)])
        let preview = try await d.renderedEffectPreview(descriptor, parameters: parameters, bypass: false)
        await d.applyEffect(id: descriptor.id, parameters: parameters)?.value
        var actual = [[Float]](repeating: [], count: 2)
        try MixdownRenderer(project: d.project, store: d.store.blocks,
            options: MixdownOptions(range: TimeRange(0, 2)), effectFactory: SoniqueEffects.factory).render { chunk in
                for c in actual.indices { actual[c].append(contentsOf: chunk[c]) }
            }
        #expect(preview == actual)
    }

}
