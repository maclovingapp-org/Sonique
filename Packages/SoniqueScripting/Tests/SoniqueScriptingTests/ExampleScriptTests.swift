import Foundation
import Testing
@testable import SoniqueScripting

@MainActor @Suite struct ExampleScriptTests {
    let host = MockHost()

    init() { host.rate = 8_000 }

    func run(_ fileName: String) async throws -> CommandValue {
        let example = try #require(ExampleScripts.all.first { $0.fileName == fileName })
        return try await ScriptRuntime(host: host).run(example.source, name: example.name)
    }

    func count(_ id: String) -> Int { host.executedIDs.filter { $0 == id }.count }

    @Test func tenExamplesShipWithMetadataAndValidSyntax() {
        let all = ExampleScripts.all
        #expect(all.count == 10)
        #expect(Set(all.map(\.name)).count == 10)
        #expect(ExampleScripts.example(named: "Batch podcast cleanup") != nil)
        for example in all {
            #expect(!example.summary.isEmpty, "\(example.fileName) has no @description")
            #expect(ScriptRuntime.checkSyntax(example.source, name: example.name) == nil, "\(example.fileName) does not parse")
        }
    }

    @Test func examplesOnlyUseKnownCommandIDs() {
        let known = Set(CoreCommandCatalog.allEntries.map(\.info.id))
        let effectCall = /sonique\.effect\("([A-Za-z]+)"/
        let coreKey = /sonique\.core\.([A-Za-z]+)/
        let keys = Set(CoreCommandCatalog.allEntries.map(\.key))
        for example in ExampleScripts.all {
            for match in example.source.matches(of: effectCall) {
                #expect(known.contains(CoreCommandID.effect(String(match.output.1))), "\(example.fileName): unknown effect \(match.output.1)")
            }
            for match in example.source.matches(of: coreKey) {
                #expect(keys.contains(String(match.output.1)), "\(example.fileName): unknown core id \(match.output.1)")
            }
        }
    }

    @Test func normalizeEachClip() async throws {
        host.addAudioTrack(name: "A", channels: [[Float](repeating: 0.1, count: 800)])
        host.addAudioTrack(name: "B", channels: [[Float](repeating: 0.2, count: 1600)])
        _ = try await run("01-normalize-each-clip.sonique.js")
        #expect(count(CoreCommandID.normalize) == 2)
        #expect(host.executed.first { $0.id == CoreCommandID.normalize }?.params["peakLevel"] == -1)
    }

    @Test func exportChapters() async throws {
        host.addAudioTrack(name: "Book", channels: [[Float](repeating: 0.1, count: 8_000 * 30)])
        for (t, text) in [(0.0, "Intro"), (10.0, "Part: One"), (20.0, "End")] {
            _ = try await host.execute(CoreCommandID.addLabel, ["start": .number(t), "text": .string(text)])
        }
        host.chooseFolderResult = "/tmp/chapters"
        _ = try await run("02-export-chapters.sonique.js")
        #expect(host.exported.map(\.url.path) == ["/tmp/chapters/1 Intro.m4a", "/tmp/chapters/2 Part- One.m4a", "/tmp/chapters/3 End.m4a"])
        #expect(host.exported.allSatisfy { $0.options["range"] == "selection" && $0.format == "m4a" })
        #expect(host.exported[1].options["metadata"]?["trackNumber"] == 2)
    }

    @Test func podcastCleanupChain() async throws {
        host.addAudioTrack(name: "Voice", channels: [[Float](repeating: 0.1, count: 800)])
        _ = try await run("03-podcast-cleanup.sonique.js")
        #expect(host.executedIDs == [CoreCommandID.selectAll, CoreCommandID.highPass, CoreCommandID.noiseSuppression,
                                     CoreCommandID.compressor, CoreCommandID.loudnessNormalization, CoreCommandID.limiter])
        #expect(host.executed[1].params["frequency"] == 80)
        #expect(host.executed[4].params["target"] == -16)
        #expect(host.executed[5].params["ceiling"] == -1)
    }

    @Test func testToneSequence() async throws {
        _ = try await run("04-test-tone-sequence.sonique.js")
        #expect(count(CoreCommandID.tone) == 9)
        #expect(count(CoreCommandID.addLabel) == 9)
        #expect(host.tracks.first?.name == "Test tones")
        #expect(host.tracks.last?.labels.map(\.text).contains("1 kHz") == true)
    }

    @Test func labelEveryNSeconds() async throws {
        host.addAudioTrack(name: "Long", channels: [[Float](repeating: 0, count: 8_000 * 95)])
        _ = try await run("05-label-every-n-seconds.sonique.js")
        let labels = host.tracks.first { $0.kind == "label" }?.labels ?? []
        #expect(labels.map(\.start) == [0, 30, 60, 90])
        #expect(labels.last?.text == "Marker 4 (1:30)")
    }

    @Test func fadeClipEdges() async throws {
        host.addAudioTrack(name: "A", channels: [[Float](repeating: 0.1, count: 800)])
        host.addAudioTrack(name: "B", channels: [[Float](repeating: 0.1, count: 800)])
        _ = try await run("06-fade-clip-edges.sonique.js")
        #expect(count(CoreCommandID.fadeIn) == 2)
        #expect(count(CoreCommandID.fadeOut) == 2)
    }

    @Test func swapStereoChannels() async throws {
        let n = 8_000 * 12 + 5
        let id = host.addAudioTrack(name: "Stereo", channels: [[Float](repeating: 1, count: n), [Float](repeating: -1, count: n)])
        _ = try await run("07-swap-stereo-channels.sonique.js")
        let t = try #require(host.tracks.first { $0.id == id })
        #expect(t.channels[0].count == n && t.channels[1].count == n)
        #expect(t.channels[0].allSatisfy { $0 == -1 })
        #expect(t.channels[1].allSatisfy { $0 == 1 })
    }

    @Test func reportLoudness() async throws {
        host.addAudioTrack(name: "Half", channels: [[Float](repeating: 0.5, count: 8_000)])
        let rows = try await run("08-report-loudness.sonique.js")
        #expect(rows == 1)
        let line = try #require(host.executed.last { $0.id == CoreCommandID.measureLoudness })
        #expect(line.params["tracks"]?.arrayValue?.count == 1)
        // The mock console output contains the sample-computed peak: 20·log10(0.5) = −6.0 dBFS.
    }

    @Test func removeLongSilences() async throws {
        let rate = 8_000
        var x = [Float](repeating: 0, count: rate * 5)
        for i in 0..<rate { x[i] = i.isMultiple(of: 2) ? 0.5 : -0.5 }
        for i in (rate * 4)..<(rate * 5) { x[i] = i.isMultiple(of: 2) ? 0.5 : -0.5 }
        host.addAudioTrack(name: "Talk", channels: [x])
        let gaps = try await run("09-remove-long-silences.sonique.js")
        #expect(gaps == 1)
        #expect(count(CoreCommandID.delete) == 1)
        let select = try #require(host.executed.last { $0.id == CoreCommandID.selectRange && ($0.params["end"]?.doubleValue ?? 0) > 0 })
        #expect(abs((select.params["start"]?.doubleValue ?? 0) - 1.25) < 1e-6)
        #expect(abs((select.params["end"]?.doubleValue ?? 0) - 3.75) < 1e-6)
    }

    @Test func pingPongDelay() async throws {
        let n = 8_000
        var impulse = [Float](repeating: 0, count: n)
        impulse[0] = 1
        let id = host.addAudioTrack(name: "Drums", channels: [impulse, impulse])
        _ = try await run("10-ping-pong-delay.sonique.js")
        let t = try #require(host.tracks.first { $0.id == id })
        let d = 2_400   // 0.3 s at 8 kHz
        #expect(t.channels[0][0] == 1 && t.channels[1][0] == 1)
        #expect(abs(t.channels[0][d] - 0.4) < 1e-6)       // first echo on the left
        #expect(abs(t.channels[1][d]) < 1e-6)
        #expect(abs(t.channels[1][2 * d] - 0.2) < 1e-6)   // bounces to the right, × feedback
        #expect(abs(t.channels[0][2 * d]) < 1e-6)
        #expect(abs(t.channels[0][3 * d] - 0.1) < 1e-6)   // and back to the left
    }
}
