import AppKit
import Foundation
import SoniqueAudio
import SoniqueCore
import SoniqueDSP
import SoniqueIO
import SoniquePlugins
import Testing
@testable import SoniqueUI

@MainActor @Suite(.serialized) struct EndToEndEditingTests {
    @Test func closingCancelsScheduledClipPreparation() throws {
        let d = try UIFixtures.document()
        d.edit("Pitch") { p, _ in p.tracks[0].clips[0].pitchCents = 400 }
        d.scheduleClipRenders()
        let scheduled = try #require(d.renderBookkeeping.debounce)
        d.documentWillClose()
        #expect(scheduled.isCancelled)
    }

    @Test func offlineAudioUnitsAreIndependentAndRepeatable() async throws {
        let host = try await AudioUnitHost.load(AudioUnitComponentID("aufx", "lpas", "appl"))
        let live = AudioUnitProcessor(host: host)
        live.prepare(sampleRate: 48_000, maximumFrames: 512, channelCount: 1)
        let d = try UIFixtures.document(seconds: 0.2)
        var project = d.project
        let effect = EffectInstance(effectID: "au:aufx.lpas.appl", parameters: EffectParameters(["0": .number(100)]), audioUnit: host.makeReference())
        project.tracks[0].effects = [effect]
        let source = project, blocks = d.store.blocks
        try await Task.detached {
            let first = try OfflineRenderEffects(project: source, options: MixdownOptions())
            let second = try OfflineRenderEffects(project: source, options: MixdownOptions())
            let a = try #require(first.factory(effect, 48_000, 4_096, 1) as? AudioUnitProcessor)
            let b = try #require(second.factory(effect, 48_000, 4_096, 1) as? AudioUnitProcessor)
            #expect(a !== live && b !== live && a !== b)
            let one = try MixdownRenderer(project: source, store: blocks, effectFactory: first.factory).renderAll()
            let two = try MixdownRenderer(project: source, store: blocks, effectFactory: second.factory).renderAll()
            try first.validate(); try second.validate()
            #expect(one == two)
            #expect((one[0].dropFirst(2_000).map { abs($0) }.max() ?? 1) < 0.03)
            #expect(live.preparedFormat?.maximumFrames == 512)
        }.value
    }

    @Test func missingAudioUnitFailsExportAndPreservesPreviousFile() async throws {
        let d = try UIFixtures.document(seconds: 0.1)
        var project = d.project
        let missing = AudioUnitComponentID("aufx", "none", "xxxx")
        let reference = AudioUnitReference(type: missing.type, subtype: missing.subtype, manufacturer: missing.manufacturer, name: "Missing effect", manufacturerName: "Test")
        project.tracks[0].effects = [EffectInstance(effectID: "au:aufx.none.xxxx", parameters: EffectParameters(), audioUnit: reference)]
        let url = FileManager.default.temporaryDirectory.appending(path: "sonique-au-failure-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let previous = Data("Previous export".utf8)
        try previous.write(to: url)
        let job = ExportJob(project: project, store: d.store.blocks, range: nil, trackIDs: nil, settings: .defaults(for: .wav),
                            includeMasterEffects: true, normalize: false, trimSilence: false, metadata: ProjectMetadata(), chapters: [], url: url)
        _ = await Task.detached { #expect(throws: (any Error).self) { try ExportRunner.run(job) { _ in } } }.value
        #expect(try Data(contentsOf: url) == previous)
    }

    func sourceFile(in folder: URL, name: String, rate: Double, channels: Int, seconds: Double = 0.6) throws -> URL {
        let url = folder.appending(path: name + ".wav")
        var settings = ExportSettings.defaults(for: .wav)
        settings.sampleRate = rate
        settings.channelCount = channels
        settings.pcmFormat = .float32
        settings.dither = .none
        let writer = try AudioFileWriter(url: url, settings: settings, inputSampleRate: rate, inputChannelCount: channels,
                                        metadata: ProjectMetadata(), chapters: [])
        let frames = Int(rate * seconds)
        let signal = (0..<frames).map { Float(sin(2 * Double.pi * 440 * Double($0) / rate)) * 0.2 }
        try signal.withUnsafeBufferPointer { try writer.write(Array(repeating: $0, count: channels), frameCount: frames) }
        try writer.finish()
        return url
    }

    @Test(arguments: ExportFormat.allCases.filter(\.isAvailable))
    func importEditSaveReopenExportAndReimport(format: ExportFormat) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sonique-workflow-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mono = try sourceFile(in: folder, name: "Voice", rate: 44_100, channels: 1)
        let stereo = try sourceFile(in: folder, name: "Music", rate: 48_000, channels: 2)
        let d = try UIFixtures.document()
        d.settings.prefs.quality.keepNativeRateOnImport = false
        d.edit("Empty") { p, s in p.tracks = []; s = Selection() }
        await d.importFiles([mono, stereo], at: 0, intoSelectedTrack: false)?.value
        #expect(d.project.audioTracks.count == 2)
        #expect(d.project.audioTracks.map(\.channelCount) == [1, 2])
        d.select { p, s in s.trackIDs = [p.tracks[0].id]; s.setRange(0.1, 0.3) }
        d.split()
        #expect(d.project.tracks[0].clips.count == 3)
        d.copy()
        d.select { _, s in s.setCursor(0.4); s.clipIDs = [] }
        d.paste()
        let pasted = d.project
        d.store.undo(); d.store.redo()
        #expect(d.project == pasted)
        d.selectAll()
        await d.applyEffect(id: "sonique.fadeOut", parameters: EffectParameters())?.value
        let package = folder.appending(path: "Session.sonique")
        try ProjectPackage.write(project: d.project, history: d.store.history, thumbnailPNG: nil, store: d.store.blocks, to: package,
                                 manifest: ProjectManifest(project: d.project, appVersion: "2.0.0", appBuild: "1", created: Date()))
        let loaded = try ProjectPackage.read(from: package)
        let blocks = try BlockStore.temporary()
        defer { try? FileManager.default.removeItem(at: blocks.workingDirectory) }
        blocks.addReadRoot(package)
        #expect(loaded.project == d.project)
        #expect(loaded.history == d.store.history)
        let before = try MixdownRenderer(project: d.project, store: d.store.blocks, effectFactory: SoniqueEffects.factory).renderAll()
        let reopened = try MixdownRenderer(project: loaded.project, store: blocks, effectFactory: SoniqueEffects.factory).renderAll()
        #expect(before == reopened)
        let url = folder.appending(path: "Finished.\(format.fileExtension)")
        var settings = ExportSettings.defaults(for: format)
        if settings.format.supportedSampleRates.contains(48_000) { settings.sampleRate = 48_000 }
        settings.dither = .none
        try ExportRunner.run(ExportJob(project: loaded.project, store: blocks, range: nil, trackIDs: nil, settings: settings,
            includeMasterEffects: true, normalize: false, trimSilence: false, metadata: ProjectMetadata(), chapters: [], url: url)) { _ in }
        let imported = try await AudioImport.importAudio(from: url, store: blocks, targetSampleRate: 48_000) { _ in }
        #expect(abs(Double(imported.frameCount) / imported.sampleRate - d.project.duration) < 0.13, "\(format) duration")
        let samples = try SequenceReader(store: blocks, sequence: imported.channels[0]).readAll()
        #expect(samples.allSatisfy { $0.isFinite })
        #expect((samples.map { abs($0) }.max() ?? 0) > 0.01, "\(format) exported audible data")
        if format.isLossless {
            let n = min(samples.count, reopened[0].count)
            let difference = (0..<n).map { abs(samples[$0] - reopened[0][$0]) }.max() ?? 0
            #expect(difference < 0.0001, "\(format) preserved rendered samples")
        }
    }

    @Test func cancellingImportLeavesNoPartialTrackAndAllowsRetry() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sonique-import-cancel-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try sourceFile(in: folder, name: "Long", rate: 48_000, channels: 2, seconds: 10)
        let d = try UIFixtures.document()
        let before = d.project
        let task = try #require(d.importFiles([url], at: 1, intoSelectedTrack: false))
        #expect(d.importFiles([url], at: 2, intoSelectedTrack: false) == nil, "Concurrent imports must not replace each other's previews")
        await Task.yield()
        task.cancel()
        await task.value
        #expect(d.project == before)
        #expect(d.pendingImport == nil && d.hud == nil && !d.store.isPreviewing)
        await d.importFiles([url], at: 1, intoSelectedTrack: false)?.value
        #expect(d.project.audioTracks.count == 2)
    }

    @Test func explicitExportSelectionKeepsItsExactLength() throws {
        let d = try impulseDocument()
        let url = FileManager.default.temporaryDirectory.appending(path: "sonique-exact-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let job = ExportJob(project: d.project, store: d.store.blocks, range: TimeRange(0, 0.2), trackIDs: nil,
                            settings: .defaults(for: .wav), includeMasterEffects: true, normalize: false, trimSilence: false,
                            metadata: ProjectMetadata(), chapters: [], url: url)
        try ExportRunner.run(job) { _ in }
        #expect(try AudioImport.probe(url).duration == 0.2)
    }
    @Test func accessibleClipsSelectAndMoveWithoutPointerCoordinates() throws {
        let d = try UIFixtures.document()
        d.edit("Destination") { p, _ in p.tracks.append(Track.audio(name: "Destination", channels: 2)) }
        let lane = LaneInteractionView(model: d)
        let clip = try #require(lane.accessibilityChildren()?.first as? AccessibleTimelineClip)
        #expect(clip.isAccessibilityEnabled())
        #expect(clip.accessibilityLabel()?.contains("Tone") == true)
        #expect(clip.accessibilityPerformPress())
        #expect(d.selection.clipIDs == [clip.id])
        #expect(lane.accessMoveClip(clip.id, trackOffset: 1))
        #expect(d.project.tracks[1].clips.first?.id == clip.id)
        #expect(clip.accessibilityLabel()?.contains("Destination") == true)
        #expect(clip.isAccessibilitySelected())
        d.store.undo()
        #expect(d.project.tracks[0].clips.first?.id == clip.id)
    }
    func impulseDocument() throws -> DocumentModel {
        let d = try UIFixtures.document(seconds: 0.2)
        var signal = [Float](repeating: 0, count: 9_600)
        signal[9_000] = 0.5
        let sequence = try d.store.blocks.writeSequence(signal)
        d.edit("Impulse and echo") { p, s in
            p.tracks[0].clips = [Clip(name: "Impulse", start: 0, sampleRate: 48_000, channels: [sequence])]
            p.tracks[0].effects = [EffectInstance(effectID: "sonique.echo", parameters: EffectParameters(["delay": .number(0.1), "decay": .number(0.5)]))]
            s.trackIDs = [p.tracks[0].id]
        }
        return d
    }

    @Test func fullExportIncludesEchoAfterTheLastClip() throws {
        let d = try impulseDocument()
        let url = FileManager.default.temporaryDirectory.appending(path: "sonique-tail-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        var settings = ExportSettings.defaults(for: .wav)
        settings.pcmFormat = .float32
        settings.dither = .none
        let job = ExportJob(project: d.project, store: d.store.blocks, range: nil, trackIDs: nil,
                            settings: settings, includeMasterEffects: true, normalize: false, trimSilence: false,
                            metadata: ProjectMetadata(), chapters: [], url: url)
        try ExportRunner.run(job) { _ in }
        let info = try AudioImport.probe(url)
        #expect(info.duration > 0.3, "The first echo occurs after the source clip ends")
    }

    @Test func makingEchoPermanentPreservesBoundariesAndClipShaping() async throws {
        let d = try impulseDocument()
        d.edit("Split and shape") { p, _ in
            Edit.splitTrack(&p.tracks[0], at: 0.195)
            p.tracks[0].clips[0].gainDB = -6
            p.tracks[0].clips[0].fadeIn = Fade(length: 0.1)
            p.tracks[0].pan = -0.3
            p.tracks[0].gainDB = -4
            p.masterGainDB = -2
        }
        let before = d.project
        let reference = try MixdownRenderer(project: before, store: d.store.blocks,
            options: MixdownOptions(range: TimeRange(0, 1.2)), effectFactory: SoniqueEffects.factory).renderAll()
        let id = try #require(before.tracks[0].effects.first?.id)
        d.confirm = { _ in true }
        d.makeRackEffectPermanent(id, from: .track(before.tracks[0].id))
        try await UIFixtures.waitForIdle(d)
        let actual = try MixdownRenderer(project: d.project, store: d.store.blocks,
            options: MixdownOptions(range: TimeRange(0, 1.2)), effectFactory: SoniqueEffects.factory).renderAll()
        let difference = zip(reference[0], actual[0]).map { abs($0 - $1) }.max() ?? 0
        #expect(difference < 0.00001, "Making a live effect permanent must preserve its audible result, including its tail")
        d.store.undo()
        #expect(d.project == before)
    }
}
