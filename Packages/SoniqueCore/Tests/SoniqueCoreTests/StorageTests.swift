import Foundation
import Testing
@testable import SoniqueCore

@Suite struct StorageTests {
    func ramp(_ n: Int, offset: Float = 0) -> [Float] { (0..<n).map { Float($0) * 1e-6 + offset } }

    @Test func writeReadRoundTripAcrossBlocks() throws {
        let store = try BlockStore.temporary()
        let data = ramp(BlockStore.maxBlockSamples * 2 + 1234, offset: 0.1)
        let seq = try store.writeSequence(data)
        #expect(seq.length == Int64(data.count))
        #expect(seq.blocks.count == 3)
        let reader = SequenceReader(store: store, sequence: seq)
        let back = try reader.read(from: Int64(BlockStore.maxBlockSamples - 10), count: 20)
        #expect(back == Array(data[(BlockStore.maxBlockSamples - 10)..<(BlockStore.maxBlockSamples + 10)]))
        #expect(try reader.readAll() == data)
    }

    @Test func dedupAndSilence() throws {
        let store = try BlockStore.temporary()
        let a = try store.writeSequence(ramp(1000, offset: 0.5))
        let b = try store.writeSequence(ramp(1000, offset: 0.5))
        #expect(a == b)
        let z = try store.writeSequence([Float](repeating: 0, count: 500))
        #expect(z.blocks.first?.id == .silence)
        #expect(store.workingBlockIDs().count == 1)
    }

    @Test func sliceAndReplace() throws {
        let store = try BlockStore.temporary()
        let data = ramp(5000, offset: 0.2)
        let seq = try store.writeSequence(data)
        let s = seq.slice(from: 100, count: 200)
        #expect(try SequenceReader(store: store, sequence: s).readAll() == Array(data[100..<300]))
        let r = seq.replacing(from: 1000, count: 500, with: .silence(length: 10))
        #expect(r.length == 4510)
        let rr = try SequenceReader(store: store, sequence: r).readAll()
        #expect(Array(rr[0..<1000]) == Array(data[0..<1000]))
        #expect(rr[1005] == 0)
        #expect(Array(rr[1010...]) == Array(data[1500...]))
    }

    @Test func summaryMatchesData() throws {
        let store = try BlockStore.temporary()
        var data = [Float](repeating: 0.1, count: 70_000)
        data[300] = 0.9
        data[301] = -0.8
        let seq = try store.writeSequence(data)
        let s = try store.summary(seq.blocks[0].id)
        #expect(s.fine.count == (70_000 + 255) / 256)
        #expect(s.fine[1].max == 0.9)
        #expect(s.fine[1].min == -0.8)
        #expect(s.coarse.count == 2)
    }

    @Test func garbageCollectionKeepsReachable() throws {
        let store = try BlockStore.temporary()
        let keep = try store.writeSequence(ramp(100, offset: 0.3))
        _ = try store.writeSequence(ramp(100, offset: 0.4))
        #expect(store.workingBlockIDs().count == 2)
        store.collectGarbage(reachable: keep.blockIDs)
        #expect(store.workingBlockIDs() == keep.blockIDs)
        #expect(try SequenceReader(store: store, sequence: keep).readAll().count == 100)
    }

    @Test func packageRoundTrip() throws {
        let store = try BlockStore.temporary()
        let seq = try store.writeSequence(ramp(48_000, offset: 0.25))
        var track = Track.audio(name: "Voice", channels: 1)
        var clip = Clip(name: "Take 1", start: 1.5, sampleRate: 48_000, channels: [seq])
        clip.envelope.insert(EnvelopePoint(time: 0.5, value: 0.5))
        clip.fadeIn = Fade(length: 0.1, shape: .cosine)
        track.clips = [clip]
        var labels = Track.labels()
        labels.labels = [Label(start: 1, end: 2, text: "Intro")]
        var project = Project(sampleRate: 48_000, tracks: [track, labels])
        project.metadata.artist = "Sonique"
        var history = UndoHistory(initial: project)
        history.push("Edit", project: project, selection: Selection(start: 1, end: 2))

        let url = FileManager.default.temporaryDirectory.appending(path: "rt-\(UUID()).sonique")
        try ProjectPackage.write(project: project, history: history, thumbnailPNG: Data([1, 2, 3]), store: store, to: url,
                                 manifest: ProjectManifest(project: project, appVersion: "1.0", appBuild: "1", created: Date()))
        let loaded = try ProjectPackage.read(from: url)
        #expect(loaded.project == project)
        #expect(loaded.history == history)
        #expect(loaded.manifest?.artist == "Sonique")

        // Blocks readable from the package via a fresh store.
        let fresh = try BlockStore.temporary()
        fresh.addReadRoot(url)
        let data = try SequenceReader(store: fresh, sequence: loaded.project.tracks[0].clips[0].channels[0]).readAll()
        #expect(data == ramp(48_000, offset: 0.25))
    }

    @Test func timeFormatsRoundTrip() {
        let ctx = TimeContext(sampleRate: 48_000, tempo: 120, timeSignature: TimeSignature(4, 4))
        for f in TimeFormat.allCases {
            let s = f.format(83.5, context: ctx)
            let back = f.parse(s, context: ctx) ?? -1
            #expect(abs(back - 83.5) < (f == .hhmmss ? 0.51 : 0.05), "\(f): \(s) -> \(back)")
        }
        #expect(TimeFormat.beatsAndBars.format(2.0, context: ctx) == "002.1.000")
    }

    @Test func envelopeInterpolates() {
        var e = Envelope()
        e.insert(EnvelopePoint(time: 0, value: 0))
        e.insert(EnvelopePoint(time: 2, value: 1))
        #expect(abs(e.value(at: 1) - 0.5) < 1e-9)
        #expect(e.value(at: -1) == 0)
        #expect(e.value(at: 5) == 1)
    }
}

@Suite struct ConcurrentWriteTests {
    /// Regression: identical content written from many threads at once must not throw.
    @Test func concurrentIdenticalWritesSucceed() async throws {
        let store = try BlockStore.temporary()
        let data = (0..<50_000).map { Float($0) * 1e-5 + 0.01 }
        try await withThrowingTaskGroup(of: SampleSequence.self) { group in
            for _ in 0..<16 { group.addTask { try store.writeSequence(data) } }
            var results = [SampleSequence]()
            for try await r in group { results.append(r) }
            #expect(Set(results).count == 1)
        }
        #expect(store.workingBlockIDs().count == 1)
    }
}
