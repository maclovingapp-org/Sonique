import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueAudio

@Suite struct LeftoverFilesTests {
    @Test func removesOldFoldersButKeepsRecordingsAndThisRun() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appending(path: "leftovers-\(UUID())")
        defer { try? fm.removeItem(at: base) }
        let working = base.appending(path: "Working"), tmp = base.appending(path: "tmp")
        func folder(_ parent: URL, _ name: String, journal: Bool = false) throws -> URL {
            let f = parent.appending(path: name)
            try fm.createDirectory(at: f.appending(path: "Blocks/aa"), withIntermediateDirectories: true)
            if journal {
                try fm.createDirectory(at: f.appending(path: "Recovery"), withIntermediateDirectories: true)
                try Data("{}".utf8).write(to: f.appending(path: "Recovery/Recording-1.json"))
            }
            return f
        }
        let orphan = try folder(working, UUID().uuidString)
        let recording = try folder(working, UUID().uuidString, journal: true)
        let stranger = try folder(working, "Not Sonique's")
        let clipboard = try folder(tmp, "Sonique-\(UUID().uuidString)")
        let other = try folder(tmp, "Other")
        Thread.sleep(forTimeInterval: 0.05)
        let launch = Date()
        Thread.sleep(forTimeInterval: 0.05)
        let current = try folder(working, UUID().uuidString)
        #expect(LeftoverFiles.remove(workingBase: working, temporary: tmp, before: launch) == 2)
        #expect(!fm.fileExists(atPath: orphan.path) && !fm.fileExists(atPath: clipboard.path))
        for kept in [recording, stranger, other, current] { #expect(fm.fileExists(atPath: kept.path)) }
    }
}

@Suite struct DamagedAudioTests {
    /// Puts out NaN for its first block, then passes audio through.
    final class NaNOnce: RealtimeProcessor, @unchecked Sendable {
        private var fired = false
        var latencyFrames: Int { 0 }
        var tailFrames: Int { 0 }
        func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {}
        func setParameters(_ parameters: EffectParameters) {}
        func reset() {}
        func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
            guard !fired else { return }
            fired = true
            for c in 0..<channelCount { for i in 0..<frameCount { channels[c][i] = .nan } }
        }
    }

    /// One bad block must not silence the filters after it for the rest of the mix.
    @Test func nanFromAnEffectDoesNotSpreadThroughTheChain() throws {
        let store = try Fixture.store()
        var track = Fixture.track("T", clips: [try Fixture.clip([Fixture.constant(0.25, count: 48_000)], start: 0, store: store)])
        track.effects = [EffectInstance(effectID: "test.nan", parameters: EffectParameters()), EffectInstance(effectID: "sonique.reverb", parameters: EffectParameters())]
        let real = RealtimeEffects.registryFactory
        let mix = MixdownRenderer(project: Fixture.project([track]), store: store) { i, sr, n, ch in
            i.effectID == "test.nan" ? NaNOnce() : real(i, sr, n, ch)
        }
        let out = try mix.renderAll()
        #expect(out.allSatisfy { $0.allSatisfy(\.isFinite) })
        #expect(out[0][40_000...].contains { abs($0) > 0.01 })
    }

    @Test func nanSamplesInAProjectDoNotReachTheOutput() throws {
        let store = try Fixture.store()
        var samples = Fixture.constant(0.25, count: 48_000)
        samples[100] = .nan
        samples[200] = .infinity
        let track = Fixture.track("T", clips: [try Fixture.clip([samples], start: 0, store: store)])
        let out = try MixdownRenderer(project: Fixture.project([track]), store: store).renderAll()
        #expect(out.allSatisfy { $0.allSatisfy(\.isFinite) })
        #expect(out[0][100] == 0 && out[0][101] != 0)
    }

    /// Playback skips audio it can't read; an export must say so rather than write a silent hole.
    @Test func mixdownFailsWhenAudioIsMissing() throws {
        let store = try Fixture.store()
        let track = Fixture.track("T", clips: [try Fixture.clip([Fixture.constant(0.25, count: 4_800)], start: 0, store: store)])
        store.collectGarbage(reachable: [])
        #expect(throws: BlockStoreError.self) { try MixdownRenderer(project: Fixture.project([track]), store: store).renderAll() }
    }
}

@Suite struct RecordingFailureTests {
    /// When the disk refuses the recording, the writer must report it instead of only logging it.
    @Test func writeFailureIsReported() throws {
        let store = try Fixture.store()
        let capture = CaptureControl()
        let core = InputCore(channels: 1, sampleRate: Fixture.rate, maxFrames: 4_096, capture: capture)
        capture.startNow()
        let target = TakeTarget(trackID: UUID(), inputChannels: [0], clipName: "A", newTrackName: nil)
        let writer = RecordingWriter(plan: RecordingTests.plan(targets: [target], flush: 0.1), source: CaptureSource(core), store: store)
        #expect(writer.writeError == nil)
        // A plain file where the block folder should be makes every write fail, like a full disk.
        let fm = FileManager.default
        try fm.removeItem(at: store.workingDirectory)
        try Data().write(to: store.workingDirectory)
        defer { try? fm.removeItem(at: store.workingDirectory) }
        writer.start()
        var t = 0.0
        RecordingTests.feed(core, frames: 24_000, block: 480, startValue: 1, sampleTime: &t)
        capture.disarm()
        _ = writer.finish()
        #expect(writer.writeError != nil)
    }
}
