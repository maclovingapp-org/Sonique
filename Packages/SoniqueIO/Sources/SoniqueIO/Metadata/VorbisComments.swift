import Foundation
import SoniqueCore

/// Vorbis comment blocks (Ogg Vorbis, Opus `OpusTags`, FLAC `VORBIS_COMMENT`) and FLAC picture blocks.
enum VorbisComments {
    struct Parsed {
        var vendor: String
        var comments: [(String, String)]
    }

    /// Parses a comment block, optionally preceded by `magic` (e.g. "\u{3}vorbis" or "OpusTags").
    static func parse(_ d: Data, magic: Data = Data()) -> Parsed? {
        guard d.count >= magic.count + 8, d.prefix(magic.count) == magic else { return nil }
        var r = ByteReader(d, offset: magic.count)
        let vendorLength = Int(r.u32le())
        let vendor = String(decoding: r.bytes(vendorLength), as: UTF8.self)
        let count = Int(r.u32le())
        var out: [(String, String)] = []
        for _ in 0..<min(count, 100_000) {
            let n = Int(r.u32le())
            let s = String(decoding: r.bytes(n), as: UTF8.self)
            if r.overrun { break }
            guard let eq = s.firstIndex(of: "=") else { continue }
            out.append((String(s[s.startIndex..<eq]), String(s[s.index(after: eq)...])))
        }
        return Parsed(vendor: vendor, comments: out)
    }

    /// Encodes a comment block with an optional leading magic and optional framing bit (Vorbis).
    static func encode(vendor: String, comments: [(String, String)], magic: Data = Data(), framingBit: Bool = false) -> Data {
        var w = ByteWriter()
        w.bytes(magic)
        let v = Data(vendor.utf8)
        w.u32le(UInt32(v.count))
        w.bytes(v)
        w.u32le(UInt32(comments.count))
        for (k, value) in comments {
            let entry = Data("\(k)=\(value)".utf8)
            w.u32le(UInt32(entry.count))
            w.bytes(entry)
        }
        if framingBit { w.u8(1) }
        return w.data
    }

    /// Comment fields for project metadata, chapters and artwork.
    static func fields(for m: ProjectMetadata, chapters: [ChapterMark] = [], includeArtwork: Bool = true) -> [(String, String)] {
        var out: [(String, String)] = []
        func add(_ k: String, _ v: String) { if !v.isEmpty { out.append((k, v)) } }
        add("TITLE", m.title)
        add("ARTIST", m.artist)
        add("ALBUM", m.album)
        add("ALBUMARTIST", m.albumArtist)
        add("TRACKNUMBER", m.trackNumber)
        add("DATE", m.year)
        add("GENRE", m.genre)
        add("COMMENT", m.comments)
        add("COPYRIGHT", m.copyright)
        add("COMPOSER", m.composer)
        for (k, v) in m.custom.sorted(by: { $0.key < $1.key }) { add(k.uppercased(), v) }
        for (i, c) in chapters.enumerated() {
            let key = String(format: "CHAPTER%03d", i + 1)
            out.append((key, ChapterTime.format(c.start)))
            out.append((key + "NAME", c.title))
        }
        if includeArtwork, let art = m.artwork {
            out.append(("METADATA_BLOCK_PICTURE", FLACPicture.encode(art).base64EncodedString()))
        }
        return out
    }

    /// Project metadata and chapters from comment fields.
    static func metadata(from comments: [(String, String)]) -> (ProjectMetadata, [ChapterMark]) {
        var m = ProjectMetadata()
        var chapterStarts: [Int: Double] = [:]
        var chapterNames: [Int: String] = [:]
        for (key, value) in comments {
            let k = key.uppercased()
            switch k {
            case "TITLE": m.title = value
            case "ARTIST": m.artist = value
            case "ALBUM": m.album = value
            case "ALBUMARTIST", "ALBUM ARTIST": m.albumArtist = value
            case "TRACKNUMBER": m.trackNumber = value
            case "DATE", "YEAR": m.year = value
            case "GENRE": m.genre = value
            case "COMMENT", "DESCRIPTION": m.comments = value
            case "COPYRIGHT": m.copyright = value
            case "COMPOSER": m.composer = value
            case "METADATA_BLOCK_PICTURE":
                if let d = Data(base64Encoded: value), let pic = FLACPicture.decode(d) { m.artwork = pic }
            default:
                if k.hasPrefix("CHAPTER"), let n = Int(k.dropFirst(7).prefix(3)), k.count >= 10 {
                    if k.hasSuffix("NAME") { chapterNames[n] = value } else if let t = ChapterTime.parse(value) { chapterStarts[n] = t }
                } else {
                    m.custom[key] = value
                }
            }
        }
        let starts = chapterStarts.sorted { $0.key < $1.key }
        let chapters = starts.enumerated().map { i, e in
            ChapterMark(start: e.value, end: i + 1 < starts.count ? starts[i + 1].value : e.value, title: chapterNames[e.key] ?? "")
        }
        return (m, chapters)
    }
}

/// `HH:MM:SS.mmm` chapter timestamps.
enum ChapterTime {
    static func format(_ t: Double) -> String {
        let ms = Int((max(t, 0) * 1000).rounded())
        return String(format: "%02d:%02d:%02d.%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
    }

    static func parse(_ s: String) -> Double? {
        let parts = s.split(separator: ":")
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        var t = 0.0
        for p in parts {
            guard let v = Double(p) else { return nil }
            t = t * 60 + v
        }
        return t
    }
}

/// FLAC `PICTURE` block body (also base64'd into `METADATA_BLOCK_PICTURE`).
enum FLACPicture {
    static func mimeType(_ image: Data) -> String {
        if image.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if image.starts(with: [0x47, 0x49, 0x46]) { return "image/gif" }
        return "image/jpeg"
    }

    static func encode(_ image: Data, type: UInt32 = 3) -> Data {
        var w = ByteWriter()
        w.u32be(type)
        let mime = Data(mimeType(image).utf8)
        w.u32be(UInt32(mime.count))
        w.bytes(mime)
        w.u32be(0) // description
        w.u32be(0); w.u32be(0); w.u32be(0); w.u32be(0) // width, height, depth, colors (unknown)
        w.u32be(UInt32(image.count))
        w.bytes(image)
        return w.data
    }

    static func decode(_ d: Data) -> Data? {
        var r = ByteReader(d)
        _ = r.u32be()
        r.skip(Int(r.u32be()))
        r.skip(Int(r.u32be()))
        r.skip(16)
        let n = Int(r.u32be())
        let image = r.bytes(n)
        return r.overrun || image.isEmpty ? nil : image
    }
}
