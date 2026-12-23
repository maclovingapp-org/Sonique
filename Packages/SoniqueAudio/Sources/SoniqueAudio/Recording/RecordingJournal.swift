import Foundation
import SoniqueCore

/// The crash-recovery record of a take in progress. The writer rewrites it every time it commits blocks to
/// disk, so after a crash or power cut it lists the audio that reached the disk.
public struct RecordingJournal: Codable, Sendable, Equatable {
    public struct Take: Codable, Sendable, Equatable {
        public var trackID: TrackID
        /// Track or clip name the take was going to (optional in journals written by 1.1.1).
        public var name: String?
        /// Committed audio, one sequence per channel.
        public var channels: [SampleSequence]

        public init(trackID: TrackID, name: String?, channels: [SampleSequence]) {
            self.trackID = trackID
            self.name = name
            self.channels = channels
        }

        public var frames: Int64 { channels.first?.length ?? 0 }
    }

    /// Timeline time of the first captured sample (pre-roll included).
    public var sourceStart: Double
    /// Timeline time where the visible recording starts.
    public var recordStart: Double
    public var sampleRate: Double
    public var takes: [Take]
    /// When the take started (optional in journals written by 1.1.1).
    public var created: Date?

    public init(sourceStart: Double, recordStart: Double, sampleRate: Double, takes: [Take], created: Date?) {
        self.sourceStart = sourceStart
        self.recordStart = recordStart
        self.sampleRate = sampleRate
        self.takes = takes
        self.created = created
    }

    /// Seconds of audio after the pre-roll, from the longest take.
    public var duration: Double {
        let frames = takes.map(\.frames).max() ?? 0
        let skip = max(recordStart - sourceStart, 0)
        return max(Double(frames) / max(sampleRate, 1) - skip, 0)
    }

    /// Every block the journal refers to.
    public var blockIDs: Set<BlockID> {
        var ids = Set<BlockID>()
        for t in takes { for c in t.channels { ids.formUnion(c.blockIDs) } }
        return ids
    }
}

/// A recording left behind by a crash: its journal and the working folder that holds its audio.
public struct RecoverableRecording: Sendable, Equatable {
    public var journalURL: URL
    /// The document working folder (`…/Working/<id>`), which holds the audio blocks.
    public var workingDirectory: URL
    public var journal: RecordingJournal
    public var date: Date

    /// Resolve only this journal. Other takes may share every block in the working folder.
    public func resolve() throws {
        let fm = FileManager.default
        try fm.removeItem(at: journalURL)
        let remaining = try fm.contentsOfDirectory(at: journalURL.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        if remaining.isEmpty { try fm.removeItem(at: workingDirectory) }
    }

    /// Finds journals in `workingBase/*/Recovery/*.json`, skipping folders that open documents own and
    /// journals with no audio.
    public static func scan(workingBase: URL, excluding owned: Set<URL> = []) -> [RecoverableRecording] {
        let fm = FileManager.default
        let ownedPaths = Set(owned.map { $0.standardizedFileURL.path })
        guard let folders = try? fm.contentsOfDirectory(at: workingBase, includingPropertiesForKeys: nil) else { return [] }
        var found: [RecoverableRecording] = []
        for folder in folders where !ownedPaths.contains(folder.standardizedFileURL.path) {
            let recovery = folder.appending(path: "Recovery")
            guard let files = try? fm.contentsOfDirectory(at: recovery, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for f in files where f.pathExtension == "json" {
                guard let data = try? Data(contentsOf: f), let j = try? JSONDecoder().decode(RecordingJournal.self, from: data) else { continue }
                guard j.takes.contains(where: { $0.frames > 0 }) else { continue }
                let modified = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                found.append(RecoverableRecording(journalURL: f, workingDirectory: folder, journal: j, date: j.created ?? modified))
            }
        }
        return found.sorted { $0.date < $1.date }
    }
}
