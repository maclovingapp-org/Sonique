import AppKit
import Foundation
import SoniqueAudio
import SoniqueCore
import SoniqueDSP
import SoniqueIO
import SwiftUI
import Testing
@testable import SoniqueUI

/// The three acceptance walkthroughs (BUILD_PROMPT §3), headless, on generated audio. Each step is what a
/// person does and what the interface must say back.
@MainActor
@Suite(.serialized) struct WalkthroughTests {
    private func settings() -> AppSettings { AppSettings(defaults: UserDefaults(suiteName: "SoniqueWalk-\(UUID())") ?? .standard) }

    /// A file of generated speech-like audio (bursts of a tone) on disk.
    private func audioFile(_ name: String, seconds: Double, channels: Int = 1, amplitude: Float = 0.3, hz: Double = 220) throws -> URL {
        let blocks = try BlockStore.temporary()
        let rate = 48_000.0
        let n = Int(seconds * rate)
        let samples = (0..<n).map { i -> Float in
            let t = Double(i) / rate
            let burst = t.truncatingRemainder(dividingBy: 1) < 0.7 ? 1.0 : 0.05
            return amplitude * Float(burst * sin(2 * .pi * hz * t))
        }
        var t = Track.audio(name: name, channels: channels)
        t.clips = [Clip(name: name, start: 0, sampleRate: rate, channels: try (0..<channels).map { _ in try blocks.writeSequence(samples) })]
        let p = Project(sampleRate: rate, tracks: [t])
        let url = FileManager.default.temporaryDirectory.appending(path: "Walk-\(UUID())").appending(path: "\(name).wav")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var s = ExportSettings.defaults(for: .wav)
        s.channelCount = channels
        try ExportRunner.run(ExportJob(project: p, store: blocks, range: nil, trackIDs: nil, settings: s, includeMasterEffects: false,
                                       normalize: false, trimSilence: false, metadata: ProjectMetadata(), chapters: [], url: url)) { _ in }
        return url
    }

    private func newDocument(_ project: Project = Project(sampleRate: 48_000, tracks: [Track.audio(name: "Audio 1", channels: 1)])) throws -> (DocumentModel, SimulatedTransport) {
        let blocks = try BlockStore.temporary()
        let d = DocumentModel(store: ProjectStore(project: project, blocks: blocks), settings: settings(), startEngine: false)
        let t = SimulatedTransport()
        t.onEnded = { [weak d] in d?.playbackEnded() }
        d.transport = t
        d.recorder = SimulatedRecorder(blocks: blocks, project: { d.project }, duration: nil)
        return (d, t)
    }

    // MARK: 1. Quick edit

    @Test func quickEdit() async throws {
        let url = try audioFile("Interview", seconds: 8)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        // Home › Open File: the file becomes the project's only track, named after the file.
        let (d, transport) = try newDocument()
        d.openExternalFile(url)
        await d.pendingImport?.value
        #expect(d.project.audioTracks.count == 1 && d.project.audioTracks[0].name == "Interview")
        // Drag across a mistake: the LCD's third line and the status line say what is selected.
        let track = d.project.audioTracks[0].id
        d.select { _, s in s.setRange(2, 3); s.trackIDs = [track] }
        d.setPlayhead(2, reveal: false)
        #expect(ConsoleLCD.selectionWords(d).contains("selected") && ConsoleLCD.selectionWords(d).contains("→"))
        #expect(!d.statusGuidance.isEmpty)
        // Space plays from the playhead; Space again pauses there.
        d.setPlayhead(0.5, reveal: false)
        d.togglePlayPause()
        #expect(transport.lastPlay?.start == 0.5 && d.transportStateWord == "PLAYING")
        transport.advance(by: 0.4)
        d.togglePlayPause()
        #expect(d.transportStateWord == "PAUSED" && abs(d.playheadPosition - 0.9) < 0.01)
        d.stop()
        // DELETE: the audio closes up, and the status line says what was deleted and that ⌘Z undoes it.
        d.select { _, s in s.setRange(2, 3); s.trackIDs = [track] }
        let before = d.project.duration
        d.deleteSelection()
        #expect(abs(d.project.duration - (before - 1)) < 0.01, "the gap closes")
        #expect(d.hints.current?.contains("⌘Z") == true, "status: \(d.hints.current ?? "nothing")")
        // EXPORT, MP3, Export…: a banner names the file and offers Show in Finder.
        let mp3 = try #require(ExportPreset.sharing.settings(projectRate: d.project.sampleRate))
        let out = url.deletingLastPathComponent().appending(path: "Interview.mp3")
        let done = await d.performExport(ExportJob(project: d.project, store: d.store.blocks, range: nil, trackIDs: nil, settings: mp3, includeMasterEffects: true,
                                                   normalize: false, trimSilence: false, metadata: d.project.metadata, chapters: [], url: out), revealAfter: false)
        #expect(done == out && FileManager.default.fileExists(atPath: out.path))
        #expect(d.banners.last?.message.contains("Interview.mp3") == true && d.banners.last?.actionTitle == "Show in Finder")
    }

    // MARK: 2. Record a voice

    @Test func recordAVoice() async throws {
        var voice = Track.audio(name: "Voice", channels: 1)
        voice.isArmed = false
        let (d, _) = try newDocument(Project(sampleRate: 48_000, tracks: [voice]))
        // Home › New Recording: Audio Setup with one Start Recording key; the LCD names the destination.
        d.newRecording()
        #expect(d.showAudioSetup && d.audioSetupOffersRecord)
        #expect(RecordTargetChip.text(d) == "Rec → Voice")
        d.startRecordingFromSetup()
        try await waitUntil { d.recorder.isRecording }
        #expect(d.transportStateWord == "RECORDING")
        try await Task.sleep(for: .milliseconds(400))
        // Space stops; the take is on the track, selected, and the playhead is at its end.
        d.togglePlayPause()
        #expect(!d.recorder.isRecording)
        let take = try #require(d.project.audioTracks.first?.clips.first, "the take is on Voice")
        #expect(d.selection.trackIDs.contains(d.project.audioTracks[0].id) && !d.selection.isCursor)
        #expect(abs(d.playheadPosition - take.end) < 0.05)
        // Closing the window during a recording keeps the take.
        d.record()
        try await waitUntil { d.recorder.isRecording }
        try await Task.sleep(for: .milliseconds(300))
        let clips = d.project.audioTracks.flatMap(\.clips).count
        #expect(d.prepareToClose())
        #expect(!d.recorder.isRecording && d.project.audioTracks.flatMap(\.clips).count == clips + 1)
    }

    // MARK: 3. Mix two tracks

    @Test func mixTwoTracks() async throws {
        let voiceURL = try audioFile("Voice", seconds: 6, amplitude: 0.3)
        let musicURL = try audioFile("Music", seconds: 6, channels: 2, amplitude: 0.2, hz: 330)
        defer { try? FileManager.default.removeItem(at: voiceURL.deletingLastPathComponent()); try? FileManager.default.removeItem(at: musicURL.deletingLastPathComponent()) }
        let (d, _) = try newDocument()
        // Add Audio twice: the music goes to its own track.
        await d.importFiles([voiceURL], at: 0, intoSelectedTrack: false)?.value
        d.select { _, s in s.trackIDs = [] }
        await d.importFiles([musicURL], at: 0, intoSelectedTrack: false)?.value
        let names = d.project.audioTracks.map(\.name)
        #expect(names.count == 2 && names.contains("Music"), "\(names)")
        let music = try #require(d.project.audioTracks.first { $0.name == "Music" })
        // The music's Volume knob reads in dB.
        d.updateTrack(music.id, name: "Change Volume", coalesce: true) { $0.gainDB = -12 }
        #expect(TransportZone.db(d.project.track(id: music.id)?.gainDB ?? 0) == "−12 dB")
        // Mixer from the workflow bar: every fader fully visible at 1200×760 and 880×600.
        d.panels.toggle(.mixer)
        #expect(d.panels.isInFront(.mixer))
        for size in [ConsoleMetrics.defaultWindow, ConsoleMetrics.minimumWindow] {
            let m = ConsoleMetrics(windowSize: size)
            let dock = m.bottomPanelsAsDrawer ? m.bottomDrawerHeight : min(max(240, ConsoleMetrics.bottomDockMinHeight), m.bottomDockMaxHeight)
            let content = dock - PanelHeader.height - 1
            let layout = StripLayout(contentHeight: content)
            let strip = content
            LayoutFitTests.expectFits(ChannelStrip(model: d, track: music, layout: layout).frame(height: strip), in: CGSize(width: StripLayout.width, height: strip), "Mixer at \(size)")
            LayoutFitTests.expectFits(WorkspaceView(model: d, m: m), in: CGSize(width: size.width, height: m.workspaceHeight), "workspace with the Mixer at \(size)")
        }
        // FADE OUT on the last seconds of the music works at once.
        d.select { _, s in s.setRange(4, 6); s.trackIDs = [music.id] }
        let steps = d.store.history.entries.count
        let fade = try #require(EffectRegistry.descriptor(id: "sonique.fadeOut"))
        d.openEffect(id: fade.id)
        #expect(d.sheet == nil, "no sheet: instant")
        try await UIFixtures.waitForIdle(d)
        #expect(d.store.history.entries.count == steps + 1)
        // Loudness › Measure Whole Project says whether the mix is on target, without playing.
        d.panels.show(.loudness)
        d.measureWholeProjectLoudness()
        try await UIFixtures.waitForIdle(d)
        try await waitUntil { !d.panelState.isMeasuringLoudness }
        let r = try #require(d.currentProjectLoudness)
        let verdict = LoudnessPanel.verdict(r.integrated, target: d.project.viewState.loudnessTarget)
        #expect(verdict.words == "On target" || verdict.words.hasSuffix("too loud") || verdict.words.hasSuffix("too quiet"))
        #expect(!d.isPlaying)
    }

    private func waitUntil(_ cond: () -> Bool, timeout: Double = 5) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !cond() && Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(cond(), "timed out")
    }
}
