import Foundation
import SoniqueAudio
import SoniqueCore

extension RecordingJournal {
    /// The recovered take as tracks: one audio track per take, the pre-roll trimmed off, at the time it was
    /// recorded.
    func recoveredTracks() -> [Track] {
        takes.enumerated().compactMap { i, take in
            guard take.frames > 0 else { return nil }
            let name = take.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Recovered Recording"
            var t = Track.audio(name: name, channels: max(take.channels.count, 1), color: .automatic(index: i))
            var clip = Clip(name: name, start: sourceStart, sampleRate: sampleRate, channels: take.channels)
            let skip = Int64(max(recordStart - sourceStart, 0) * sampleRate)
            clip.trimStart = min(skip, clip.sourceLength)
            clip.start = sourceStart + Double(clip.trimStart) / sampleRate
            t.clips = [clip]
            return t
        }
    }
}

extension DocumentModel {
    /// Puts a recording left behind by a crash into this (new, empty) project: its audio is copied into
    /// this project's working folder and its takes become tracks. One undo step, "Recover Recording".
    public func recoverRecording(_ found: RecoverableRecording) throws {
        let old = try BlockStore(workingDirectory: found.workingDirectory)
        try old.export(found.journal.blockIDs, toPackage: store.blocks.workingDirectory)
        // Keep recovery protection until the recovered document has itself been saved.
        let recovery = store.blocks.workingDirectory.appending(path: "Recovery")
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
        let journal = recovery.appending(path: "\(UUID().uuidString).json")
        try JSONEncoder().encode(found.journal).write(to: journal, options: .atomic)
        pendingJournals.append(journal)
        let tracks = found.journal.recoveredTracks()
        edit("Recover Recording") { p, s in
            p.tracks.removeAll { $0.kind == .audio && $0.clips.isEmpty }
            p.tracks.append(contentsOf: tracks)
            s.trackIDs = Set(tracks.map(\.id))
        }
        fitToWidth()
    }
}
