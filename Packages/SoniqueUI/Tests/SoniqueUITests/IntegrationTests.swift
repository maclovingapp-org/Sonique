import AppKit
import Foundation
import SoniqueCore
import SoniqueDSP
import SoniqueIO
import SoniqueScripting
import Testing
@testable import SoniqueUI

@MainActor
enum UIFixtures {
    static func document(seconds: Double = 2, amplitude: Float = 0.25) throws -> DocumentModel {
        let store = try BlockStore.temporary()
        let rate = 48_000.0
        let n = Int(seconds * rate)
        let sine = (0..<n).map { amplitude * Float(sin(2 * .pi * 440 * Double($0) / rate)) }
        var t = Track.audio(name: "Tone", channels: 1)
        t.clips = [Clip(name: "Tone", start: 0, sampleRate: rate, channels: [try store.writeSequence(sine)])]
        let project = Project(sampleRate: rate, tracks: [t])
        let model = DocumentModel(store: ProjectStore(project: project, blocks: store), settings: AppSettings(defaults: UserDefaults(suiteName: "SoniqueTests-\(UUID())") ?? .standard), startEngine: false)
        return model
    }

    static func waitForIdle(_ d: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(20))
        var spins = 0
        while d.hud != nil && spins < 500 {
            try await Task.sleep(for: .milliseconds(20))
            spins += 1
        }
        try await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor
@Suite struct CommandWiringTests {
    /// Every command referenced by a menu or keymap must be registered (catches typos).
    @Test func menuAndKeymapIDsAreRegistered() {
        let reg = CommandRegistry.shared
        var missing = Set<String>()
        func walk(_ nodes: [MenuNode]) {
            for n in nodes {
                switch n {
                case let .command(id): if reg.command(id) == nil { missing.insert(id.rawValue) }
                case let .submenu(_, children): walk(children)
                default: break
                }
            }
        }
        for title in MainMenuBuilder.menuOrder { walk(MainMenuBuilder.builtIn(title)) }
        walk(MainMenuBuilder.appMenu())
        walk(EffectMenus.nodes(.effect) + EffectMenus.nodes(.generator) + EffectMenus.nodes(.analyzer))
        #expect(missing.isEmpty, "Unregistered menu commands: \(missing.sorted())")
        for keymap in Keymap.all {
            let unknown = keymap.shortcuts.keys.filter { reg.command($0) == nil && $0.rawValue != "window.minimize" }
            #expect(unknown.isEmpty, "\(keymap.name) has unknown commands: \(unknown.map(\.rawValue).sorted())")
        }
    }

    @Test func keymapsHaveNoInternalConflicts() {
        for keymap in Keymap.all {
            var seen = [Shortcut: CommandID]()
            for (id, s) in keymap.shortcuts {
                if let other = seen[s] { Issue.record("\(keymap.name): \(s.displayString) used by \(id) and \(other)") }
                seen[s] = id
            }
        }
    }

    @Test func everyEffectHasACommand() {
        for d in EffectRegistry.all {
            let prefix = d.kind == .generator ? "gen" : (d.kind == .analyzer ? "an" : "fx")
            #expect(CommandRegistry.shared.command(CommandID("\(prefix).\(d.id)")) != nil, "\(d.id)")
        }
    }
}

@MainActor
@Suite struct PipelineTests {
    @Test func exportWAVAndMP3RoundTrip() async throws {
        let d = try UIFixtures.document(seconds: 2)
        for format in [ExportFormat.wav, .mp3, .flac] {
            var s = ExportSettings.defaults(for: format)
            s.sampleRate = 48_000
            s.channelCount = 2
            let url = FileManager.default.temporaryDirectory.appending(path: "sonique-export-\(UUID()).\(format.fileExtension)")
            let job = ExportJob(project: d.project, store: d.store.blocks, range: nil, trackIDs: nil, settings: s, includeMasterEffects: true,
                                normalize: format == .wav, trimSilence: false, metadata: d.project.metadata, chapters: [], url: url)
            try ExportRunner.run(job) { _ in }
            let info = try AudioImport.probe(url)
            #expect(abs(info.duration - 2) < 0.06, "\(format) duration \(info.duration)")
            #expect(info.channelCount == 2)
        }
    }

    @Test func applyNormalizeThroughDocument() async throws {
        let d = try UIFixtures.document(seconds: 1, amplitude: 0.1)
        d.selectAll()
        var p = try #require(EffectRegistry.descriptor(id: "sonique.normalize")).defaultParameters
        p.set("peakLevel", -1.0)
        await d.applyEffect(id: "sonique.normalize", parameters: p)?.value
        #expect(d.store.history.currentEntry.name == "Normalize")
        let clip = d.project.tracks[0].clips[0]
        let data = try SequenceReader(store: d.store.blocks, sequence: clip.channels[0]).readAll()
        let peak = data.map { abs($0) }.max() ?? 0
        #expect(abs(Double(peak) - pow(10, -1.0 / 20)) < 0.01)
    }

    @Test func generatorInsertsAtCursor() async throws {
        let d = try UIFixtures.document(seconds: 1)
        d.select { p, s in s.setCursor(0.5); s.trackIDs = [p.tracks[0].id] }
        let tone = try #require(EffectRegistry.descriptor(id: "sonique.tone"))
        await d.applyGenerator(tone, parameters: tone.defaultParameters, duration: 0.25)?.value
        #expect(abs(d.project.duration - 1.25) < 1e-6)
        #expect(d.project.tracks[0].clips.count == 3)
    }

    @Test func scriptHostRunsCommandsAndSamples() async throws {
        let d = try UIFixtures.document(seconds: 1)
        let host = SoniqueScriptHost.shared
        host.pinnedDocument = d
        defer { host.pinnedDocument = nil }
        let info = host.projectInfo()
        #expect(info["tracks"]?.arrayValue?.count == 1)
        let tid = try #require(info["tracks"]?[0]?["id"]?.stringValue)
        let samples = try host.readSamples(track: tid, channel: 0, start: 0, frames: 480)
        #expect(samples.count == 480)
        try host.writeSamples(track: tid, channel: 0, start: 0, samples: [Float](repeating: 0.5, count: 100))
        #expect(try host.readSamples(track: tid, channel: 0, start: 0, frames: 1)[0] == 0.5)
        _ = try await host.execute("select.range", ["start": 0.1, "end": 0.2])
        #expect(abs(d.selection.start - 0.1) < 1e-9)
        _ = try await host.execute("effect.fadeIn", [:])
        #expect(d.store.history.currentEntry.name == "Fade In")
        let loud = try await host.execute("analyze.loudness", [:])
        #expect(loud["integrated"]?.doubleValue != nil)
    }
}
