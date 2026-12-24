import Foundation
import Testing
@testable import SoniqueCore

/// Projects come from other people's disks: damaged or hostile files must be refused, never crash or read
/// memory that isn't theirs.
@Suite struct DamagedProjectTests {
    private func package() throws -> (url: URL, project: Project) {
        let store = try BlockStore.temporary()
        let seq = try store.writeSequence((0..<5_000).map { Float($0) * 1e-5 + 0.1 })
        var track = Track.audio(name: "Voice", channels: 1)
        track.clips = [Clip(name: "Take", start: 0, sampleRate: 48_000, channels: [seq])]
        let project = Project(sampleRate: 48_000, tracks: [track])
        let url = FileManager.default.temporaryDirectory.appending(path: "damaged-\(UUID()).sonique")
        try ProjectPackage.write(project: project, history: UndoHistory(initial: project), thumbnailPNG: nil, store: store, to: url,
                                 manifest: ProjectManifest(project: project, appVersion: "1.0", appBuild: "1", created: Date()))
        return (url, project)
    }

    /// Rewrites project.json with `edit` applied to the text.
    private func rewrite(_ url: URL, _ edit: (String) -> String) throws {
        let f = url.appending(path: "project.json")
        let before = try String(contentsOf: f, encoding: .utf8)
        let after = edit(before)
        #expect(after != before)
        try after.write(to: f, atomically: true, encoding: .utf8)
    }

    @Test func blockIDsCannotLeaveThePackage() throws {
        let (url, project) = try package()
        let id = project.tracks[0].clips[0].channels[0].blocks[0].id.hex
        try rewrite(url) { $0.replacingOccurrences(of: id, with: "../../../../Documents/private") }
        #expect(throws: ProjectPackageError.self) { try ProjectPackage.read(from: url) }
    }

    @Test func impossibleBlockRangesAreRefused() throws {
        for (from, to) in [("5000", "-5000"), ("5000", "9223372036854775807")] {
            let (url, _) = try package()
            try rewrite(url) { $0.replacingOccurrences(of: from, with: to) }
            #expect(throws: ProjectPackageError.self) { try ProjectPackage.read(from: url) }
        }
    }

    @Test func blockShorterThanItsRangeThrowsInsteadOfReadingPastTheEnd() throws {
        let (url, _) = try package()
        // The clip claims more samples than its block file holds.
        try rewrite(url) { $0.replacingOccurrences(of: "5000", with: "900000000") }
        let project = try ProjectPackage.read(from: url).project
        let store = try BlockStore.temporary()
        store.addReadRoot(url)
        let reader = SequenceReader(store: store, sequence: project.tracks[0].clips[0].channels[0])
        #expect(reader.length == 900_000_000)
        #expect(throws: BlockStoreError.self) { try reader.read(from: 800_000_000, count: 100) }
    }

    @Test(arguments: [
        ("\"sampleRate\" : 48000", "\"sampleRate\" : 0"), ("\"tempo\" : 120", "\"tempo\" : 0"),
        ("\"stretch\" : 1", "\"stretch\" : 0"), ("\"speed\" : 1", "\"speed\" : -1"),
        ("\"start\" : 0", "\"start\" : 1e300"), ("\"trimStart\" : 0", "\"trimStart\" : -9223372036854775808"),
    ])
    func impossibleNumbersAreRefused(from: String, to: String) throws {
        let (url, _) = try package()
        try rewrite(url) { $0.replacingOccurrences(of: from, with: to) }
        #expect(throws: ProjectPackageError.self) { try ProjectPackage.read(from: url) }
    }

    @Test func damagedUndoHistoryIsDroppedAndTheProjectOpens() throws {
        let (url, project) = try package()
        for json in [#"{"entries":[],"current":0}"#, #"{"entries":[],"current":-4}"#] {
            let data = try (Data(json.utf8) as NSData).compressed(using: .lzfse) as Data
            try data.write(to: url.appending(path: "Undo/history.lzfse"))
            let loaded = try ProjectPackage.read(from: url)
            #expect(loaded.history == nil)
            #expect(loaded.project == project)
        }
    }

    @Test func impossibleZoomFallsBackToTheDefaultView() throws {
        let (url, project) = try package()
        try rewrite(url) { $0.replacingOccurrences(of: "\"pointsPerSecond\" : 100", with: "\"pointsPerSecond\" : 1e300") }
        #expect(try ProjectPackage.read(from: url).project.viewState == project.viewState)
    }

    /// A waveform summary that doesn't fit its block (cut off, or from another file) is rebuilt.
    @Test func mismatchedSummaryIsRebuilt() throws {
        let (url, project) = try package()
        let id = project.tracks[0].clips[0].channels[0].blocks[0].id
        let short = BlockSummary(fine: [SummaryEntry(min: -1, max: 1, rms: 1)], coarse: [])
        try short.encoded().write(to: url.appending(path: BlockStore.relativePath(id, ext: "sum")))
        let store = try BlockStore.temporary()
        store.addReadRoot(url)
        #expect(try store.summary(id).fine.count == (5_000 + 255) / 256)
    }

    /// Clearing the undo history while a save is copying blocks must not take them away from it.
    @Test func garbageCollectionSparesBlocksBeingSaved() async throws {
        let store = try BlockStore.temporary()
        var all = Set<BlockID>()
        for i in 0..<300 { all.formUnion(try store.writeSequence([Float](repeating: Float(i + 1) * 1e-3, count: 64)).blockIDs) }
        let ids = all
        let url = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID())")
        let save = Task.detached { try store.export(ids, toPackage: url) }
        while !FileManager.default.fileExists(atPath: url.path) { await Task.yield() }
        store.collectGarbage(reachable: [])
        try await save.value
        store.collectGarbage(reachable: [])
        #expect(store.workingBlockIDs().isEmpty)
    }
}

@Suite struct RenderKeyTests {
    /// The key is written into saved projects, so remembering it must not change it.
    @Test func keyIsUnchangedAndFastForLongClips() throws {
        let refs = (0..<400).map { BlockRef(id: BlockID(hex: String(format: "%032x", $0 + 1)), count: BlockStore.maxBlockSamples) }
        var clip = Clip(name: "Long", start: 0, sampleRate: 48_000, channels: [SampleSequence(blocks: refs), SampleSequence(blocks: refs)])
        clip.stretch = 1.25
        #expect(clip.renderKey(projectRate: 48_000) == "65750a24f8fbe9e1aeec235b")
        let first = ContinuousClock().measure { _ = clip.renderKey(projectRate: 44_100) }
        let repeated = ContinuousClock().measure { for _ in 0..<1_000 { _ = clip.renderKey(projectRate: 44_100) } }
        print("renderKey first \(first), 1000 repeats \(repeated)")
        #expect(repeated < first * 200)
        var other = clip
        other.stretch = 1.26
        #expect(other.renderKey(projectRate: 48_000) != clip.renderKey(projectRate: 48_000))
    }
}

@MainActor
@Suite struct PreviewUndoTests {
    private func store() throws -> ProjectStore {
        ProjectStore(project: Project(sampleRate: 48_000, tracks: [.audio(name: "A", channels: 1), .audio(name: "B", channels: 1)]), blocks: try BlockStore.temporary())
    }

    /// A background render finishing (or Mute being pressed) in the middle of a drag must not swallow the drag's
    /// undo step.
    @Test func changeDuringAGestureKeepsTheUndoStep() throws {
        let s = try store()
        s.preview { p, _ in p.tracks[0].name = "Dragged" }
        s.updateWithoutUndo { $0.tracks[1].isMuted = true }
        s.commitPreview("Move")
        #expect(s.undoName == "Move")
        s.undo()
        #expect(s.project.tracks[0].name == "A")
        #expect(s.project.tracks[1].isMuted)
    }

    @Test func changeDuringAGestureDoesNotStopCancel() throws {
        let s = try store()
        s.preview { p, _ in p.tracks[0].name = "Dragged" }
        s.updateWithoutUndo { $0.tracks[1].isMuted = true }
        s.cancelPreview()
        #expect(s.project.tracks[0].name == "A")
        #expect(s.project.tracks[1].isMuted)
        #expect(!s.canUndo)
    }
}
