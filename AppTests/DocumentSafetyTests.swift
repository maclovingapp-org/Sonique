import AppKit
import Foundation
import SoniqueCore
import SoniqueUI
import Testing
@testable import Sonique

/// Saving and renaming through the real NSDocument, without any window. Files stay in a temporary folder.
@MainActor
@Suite(.serialized) struct DocumentSafetyTests {
    private static let type = SoniqueDocumentController.projectType

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "document-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func document() throws -> SoniqueDocument {
        let doc = try SoniqueDocument(type: Self.type)
        let model = try #require(doc.model)
        let seq = try model.store.blocks.writeSequence((0..<48_000).map { Float($0) * 1e-6 + 0.1 })
        model.edit("Setup") { p, _ in
            var t = Track.audio(name: "Voice", channels: 1)
            t.clips = [Clip(name: "Take", start: 0, sampleRate: p.sampleRate, channels: [seq])]
            p.tracks = [t]
        }
        return doc
    }

    private func save(_ doc: SoniqueDocument, to url: URL) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
            doc.save(to: url, ofType: Self.type, for: .saveAsOperation) { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            }
        }
    }

    /// Duplicate writes the document without a save. It used to fail for a new project, and to copy the state
    /// of the last save (losing newer edits) for a saved one.
    @Test func writingWithoutASaveUsesTheProjectAsItIsNow() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let doc = try document()
        defer { doc.close() }
        let fresh = dir.appending(path: "fresh.sonique")
        try doc.write(to: fresh, ofType: Self.type, for: .autosaveElsewhereOperation, originalContentsURL: nil)
        #expect(try ProjectPackage.read(from: fresh).project.tracks.map(\.name) == ["Voice"])

        try await save(doc, to: dir.appending(path: "saved.sonique"))
        doc.model?.edit("Rename") { p, _ in p.tracks[0].name = "Newer" }
        let copy = dir.appending(path: "copy.sonique")
        try doc.write(to: copy, ofType: Self.type, for: .autosaveElsewhereOperation, originalContentsURL: nil)
        #expect(try ProjectPackage.read(from: copy).project.tracks.map(\.name) == ["Newer"])
    }

    /// An autosave while a file is still importing must not store the unfinished clip.
    @Test func savingDuringAnImportWritesTheRecordedState() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let doc = try document()
        defer { doc.close() }
        doc.model?.store.preview { p, _ in p.tracks.append(.audio(name: "Half imported", channels: 1)) }
        let url = dir.appending(path: "during.sonique")
        try doc.write(to: url, ofType: Self.type, for: .autosaveInPlaceOperation, originalContentsURL: nil)
        let loaded = try ProjectPackage.read(from: url)
        #expect(loaded.project.tracks.map(\.name) == ["Voice"])
        #expect(loaded.history != nil)
    }

    /// A reopened project reads its audio from the package, so a rename must be followed at once.
    @Test func audioIsFoundAfterTheProjectIsRenamed() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appending(path: "Before.sonique"), second = dir.appending(path: "After.sonique")
        let original = try document()
        try await save(original, to: first)
        original.close()

        let doc = SoniqueDocument()
        defer { doc.close() }
        try doc.read(from: first, ofType: Self.type)
        doc.fileURL = first
        let model = try #require(doc.model)
        try FileManager.default.moveItem(at: first, to: second)
        doc.fileURL = second
        let sequence = model.project.tracks[0].clips[0].channels[0]
        let samples = try SequenceReader(store: model.store.blocks, sequence: sequence).read(from: 0, count: 10)
        #expect(samples[0] == 0.1)
    }
}
