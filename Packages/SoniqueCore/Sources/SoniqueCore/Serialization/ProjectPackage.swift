import Foundation
import os

/// Summary written to `manifest.json` (also read by Quick Look and Spotlight).
public struct ProjectManifest: Codable, Sendable, Hashable {
    public var formatVersion: Int
    public var appVersion: String
    public var appBuild: String
    public var created: Date
    public var modified: Date
    public var sampleRate: Double
    public var tempo: Double
    public var duration: Double
    public var trackCount: Int
    public var channelCount: Int
    public var title: String
    public var artist: String
    public var album: String

    public init(project: Project, appVersion: String, appBuild: String, created: Date, modified: Date = Date()) {
        formatVersion = Project.currentFormatVersion
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.created = created
        self.modified = modified
        sampleRate = project.sampleRate
        tempo = project.tempo
        duration = project.duration
        trackCount = project.tracks.count
        channelCount = project.audioTracks.map(\.channelCount).max() ?? 0
        title = project.metadata.title
        artist = project.metadata.artist
        album = project.metadata.album
    }
}

public enum ProjectPackageError: Error, LocalizedError {
    case notAPackage
    case unsupportedVersion(Int)
    case corrupt(String)

    public var errorDescription: String? {
        switch self {
        case .notAPackage: "This isn't a Sonique project."
        case let .unsupportedVersion(v): "This project was made by a newer version of Sonique (format \(v))."
        case let .corrupt(msg): "The project file is damaged: \(msg)"
        }
    }
}

/// Reads and writes the `.sonique` document package.
///
/// ```
/// X.sonique/
///   manifest.json   project.json   Thumbnail.png
///   Blocks/xx/<hash>.blk|.sum      Undo/history.lzfse
///   Cache/          Recovery/
/// ```
public enum ProjectPackage {
    public static let fileExtension = "sonique"
    public static let typeIdentifier = "com.macloving.sonique.project"
    static let log = Logger(subsystem: "com.macloving.sonique", category: "Package")

    public struct Loaded: Sendable {
        public var project: Project
        public var history: UndoHistory?
        public var manifest: ProjectManifest?
    }

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Writes a complete package at `url` (which must not exist or will be replaced).
    /// Blocks are APFS-cloned from the store, so saving is proportional to metadata size.
    public static func write(
        project: Project,
        history: UndoHistory?,
        thumbnailPNG: Data?,
        store: BlockStore,
        to url: URL,
        manifest: ProjectManifest
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        let enc = encoder()
        try enc.encode(manifest).write(to: url.appending(path: "manifest.json"), options: .atomic)
        try enc.encode(project).write(to: url.appending(path: "project.json"), options: .atomic)
        var reachable = project.blockIDs
        if let history {
            reachable.formUnion(history.reachableBlocks)
            let raw = try JSONEncoder().encode(history)
            let compressed = try (raw as NSData).compressed(using: .lzfse) as Data
            try fm.createDirectory(at: url.appending(path: "Undo"), withIntermediateDirectories: true)
            try compressed.write(to: url.appending(path: "Undo/history.lzfse"), options: .atomic)
        }
        try store.export(reachable, toPackage: url)
        if let thumbnailPNG { try thumbnailPNG.write(to: url.appending(path: "Thumbnail.png"), options: .atomic) }
        try fm.createDirectory(at: url.appending(path: "Cache"), withIntermediateDirectories: true)
    }

    /// Reads the project model (blocks stay on disk and are mapped lazily).
    public static func read(from url: URL) throws -> Loaded {
        let projectURL = url.appending(path: "project.json")
        guard FileManager.default.fileExists(atPath: projectURL.path) else { throw ProjectPackageError.notAPackage }
        let dec = decoder()
        let manifest = try? dec.decode(ProjectManifest.self, from: Data(contentsOf: url.appending(path: "manifest.json")))
        if let m = manifest, m.formatVersion > Project.currentFormatVersion { throw ProjectPackageError.unsupportedVersion(m.formatVersion) }
        var project: Project
        do {
            project = try dec.decode(Project.self, from: Data(contentsOf: projectURL))
            try project.validate()
        } catch let e as ProjectPackageError {
            throw e
        } catch {
            throw ProjectPackageError.corrupt(error.localizedDescription)
        }
        var history: UndoHistory?
        if let d = try? Data(contentsOf: url.appending(path: "Undo/history.lzfse")),
           let raw = try? (d as NSData).decompressed(using: .lzfse) as Data {
            history = try? JSONDecoder().decode(UndoHistory.self, from: raw)
            if let h = history, h.currentEntry.project.tracks != project.tracks || !h.entries.allSatisfy({ (try? $0.project.validate()) != nil }) { history = nil }
        }
        if !project.viewState.isUsable { project.viewState = ProjectViewState() }
        return Loaded(project: project, history: history, manifest: manifest)
    }

    public static func readManifest(at url: URL) -> ProjectManifest? {
        try? decoder().decode(ProjectManifest.self, from: Data(contentsOf: url.appending(path: "manifest.json")))
    }

    public static func thumbnailURL(in url: URL) -> URL { url.appending(path: "Thumbnail.png") }
}
