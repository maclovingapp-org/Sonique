import Foundation

/// Container families recognised from a file's leading bytes.
enum ContainerKind: Equatable {
    case wave, rf64, wave64, aiff, caf, flac, mp3, mp4, oggVorbis, oggOpus, oggOther, amr, ac3, quickTime, unknown
}

/// Identifies containers by magic numbers (extensions are only a fallback).
enum FormatSniffer {
    static func head(_ url: URL, count: Int = 4096) -> Data {
        guard let h = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? h.close() }
        return (try? h.read(upToCount: count)) ?? Data()
    }

    static func sniff(_ url: URL) -> ContainerKind {
        sniff(head(url), ext: url.pathExtension.lowercased())
    }

    static func sniff(_ d: Data, ext: String) -> ContainerKind {
        let b = [UInt8](d.prefix(64))
        func tag(_ o: Int, _ s: String) -> Bool {
            let t = Array(s.utf8)
            return b.count >= o + t.count && Array(b[o..<(o + t.count)]) == t
        }
        if tag(0, "RIFF") && tag(8, "WAVE") { return .wave }
        if tag(0, "RF64") || tag(0, "BW64") { return .rf64 }
        if tag(0, "riff") && b.count >= 16 && b[4] == 0x2E && b[5] == 0x91 { return .wave64 }
        if tag(0, "FORM") && (tag(8, "AIFF") || tag(8, "AIFC")) { return .aiff }
        if tag(0, "caff") { return .caf }
        if tag(0, "fLaC") { return .flac }
        if tag(0, "#!AMR") { return .amr }
        if tag(0, "OggS") {
            if d.range(of: Data("OpusHead".utf8)) != nil { return .oggOpus }
            if d.range(of: Data([0x01] + Array("vorbis".utf8))) != nil { return .oggVorbis }
            return .oggOther
        }
        if tag(4, "ftyp") {
            if tag(8, "qt  ") { return .quickTime }
            return .mp4
        }
        if tag(4, "moov") || tag(4, "mdat") || tag(4, "wide") || tag(4, "free") { return ext == "mov" ? .quickTime : .mp4 }
        if b.count >= 2 && b[0] == 0x0B && b[1] == 0x77 { return .ac3 }
        if tag(0, "ID3") {
            // ID3-prefixed FLAC exists, but ID3 is overwhelmingly MP3.
            return ext == "flac" ? .flac : .mp3
        }
        if b.count >= 2 && b[0] == 0xFF && (b[1] & 0xE0) == 0xE0 && ext != "aac" { return .mp3 }
        switch ext {
        case "wav", "bwf": return .wave
        case "w64": return .wave64
        case "aif", "aiff", "aifc": return .aiff
        case "caf": return .caf
        case "flac": return .flac
        case "mp3": return .mp3
        case "m4a", "m4b", "m4r", "mp4", "m4v", "aac": return .mp4
        case "mov": return .quickTime
        case "ogg", "oga": return .oggOther
        case "opus": return .oggOpus
        case "amr": return .amr
        case "ac3", "ec3", "eac3": return .ac3
        default: return .unknown
        }
    }
}
