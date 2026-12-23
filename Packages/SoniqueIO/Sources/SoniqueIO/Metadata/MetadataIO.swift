import AudioToolbox
import Foundation
import SoniqueCore

/// Reads tag metadata from any supported file (ID3v1/v2.3/v2.4, iTunes atoms, Vorbis comments,
/// RIFF INFO, BEXT, AIFF NAME/AUTH/ANNO/(c), CAF info) and exposes the standard genre list.
public enum MetadataIO {
    /// Tag metadata of the file at `url` (empty when none or unreadable).
    public static func read(from url: URL) -> ProjectMetadata { readAll(url).metadata }

    /// Chapters stored in the file (M4A/M4B chapter track or `chpl`, MP3 CHAP frames, Vorbis CHAPTERxxx).
    public static func chapters(from url: URL) -> [ChapterMark] { readAll(url).chapters }

    /// The standard ID3 genre list (192 entries), alphabetically sorted for pickers.
    public static var standardGenres: [String] {
        ID3Genres.table.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    static func readAll(_ url: URL) -> (metadata: ProjectMetadata, chapters: [ChapterMark]) {
        switch FormatSniffer.sniff(url) {
        case .wave, .rf64, .aiff:
            let (m, c) = RIFFMetadata.metadata(url)
            return (m.isEmpty ? coreAudioInfo(url) : m, c)
        case .flac:
            return FLACMetadata.read(url)
        case .mp3:
            return mp3(url)
        case .mp4, .quickTime:
            guard let moov = MP4File.moov(url) else { return (ProjectMetadata(), []) }
            return (MP4Reader.metadata(moov), MP4Reader.chapters(moov, url: url, duration: MP4Reader.movieDuration(moov)))
        case .oggVorbis:
            guard let source = try? VorbisFileSource(url: url) else { return (ProjectMetadata(), []) }
            return VorbisComments.metadata(from: source.comments)
        case .oggOpus:
            guard let reader = try? OggPacketReader(url: url), let header = try? OggOpusSource.readHeader(reader) else { return (ProjectMetadata(), []) }
            return VorbisComments.metadata(from: header.tags)
        default:
            return (coreAudioInfo(url), [])
        }
    }

    static func mp3(_ url: URL) -> (metadata: ProjectMetadata, chapters: [ChapterMark]) {
        var m = ProjectMetadata()
        var chapters: [ChapterMark] = []
        guard let h = try? FileHandle(forReadingFrom: url) else { return (m, []) }
        defer { try? h.close() }
        let fileSize = (try? h.seekToEnd()) ?? 0
        if fileSize >= 128 {
            try? h.seek(toOffset: fileSize - 128)
            if let tail = try? h.read(upToCount: 128), let v1 = ID3Reader.parseV1(tail) { m = v1 }
        }
        try? h.seek(toOffset: 0)
        let head = (try? h.read(upToCount: 10)) ?? Data()
        let size = ID3Reader.tagSize(head)
        if size > 0, size < 64 << 20 {
            try? h.seek(toOffset: 0)
            if let tag = try? h.read(upToCount: size), let v2 = ID3Reader.parseV2(tag) {
                m = RIFFMetadata.merge(m, v2.metadata)
                chapters = v2.chapters
            }
        }
        return (m, chapters)
    }

    /// Core Audio's `kAudioFilePropertyInfoDictionary` (CAF `info` chunk and other containers).
    static func coreAudioInfo(_ url: URL) -> ProjectMetadata {
        var m = ProjectMetadata()
        var fileID: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &fileID) == noErr, let fileID else { return m }
        defer { AudioFileClose(fileID) }
        var size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
        var dict: Unmanaged<CFDictionary>?
        guard AudioFileGetProperty(fileID, kAudioFilePropertyInfoDictionary, &size, &dict) == noErr,
              let info = dict?.takeRetainedValue() as? [String: Any] else { return m }
        for (k, v) in info {
            let value = "\(v)"
            switch k {
            case kAFInfoDictionary_Title: m.title = value
            case kAFInfoDictionary_Artist: m.artist = value
            case kAFInfoDictionary_Album: m.album = value
            case kAFInfoDictionary_TrackNumber: m.trackNumber = value
            case kAFInfoDictionary_Year, kAFInfoDictionary_RecordedDate: if m.year.isEmpty { m.year = value }
            case kAFInfoDictionary_Genre: m.genre = value
            case kAFInfoDictionary_Comments: m.comments = value
            case kAFInfoDictionary_Copyright: m.copyright = value
            case kAFInfoDictionary_Composer: m.composer = value
            case kAFInfoDictionary_ApproximateDurationInSeconds, kAFInfoDictionary_SourceBitDepth, kAFInfoDictionary_EncodingApplication: break
            default: m.custom[k] = value
            }
        }
        return m
    }

    /// Writes `m` as a Core Audio info dictionary (CAF `info` chunk).
    static func writeCoreAudioInfo(_ m: ProjectMetadata, to file: AudioFileID) {
        var info: [String: String] = [:]
        let pairs: [(String, String)] = [
            (kAFInfoDictionary_Title, m.title), (kAFInfoDictionary_Artist, m.artist), (kAFInfoDictionary_Album, m.album),
            (kAFInfoDictionary_TrackNumber, m.trackNumber), (kAFInfoDictionary_Year, m.year), (kAFInfoDictionary_Genre, m.genre),
            (kAFInfoDictionary_Comments, m.comments), (kAFInfoDictionary_Copyright, m.copyright), (kAFInfoDictionary_Composer, m.composer),
        ]
        for (k, v) in pairs where !v.isEmpty { info[k] = v }
        for (k, v) in m.custom where !v.isEmpty { info[k] = v }
        guard !info.isEmpty else { return }
        let dict = info as CFDictionary
        var ref = Unmanaged.passUnretained(dict)
        AudioFileSetProperty(file, kAudioFilePropertyInfoDictionary, UInt32(MemoryLayout<CFDictionary>.size), &ref)
        withExtendedLifetime(dict) {}
    }
}
