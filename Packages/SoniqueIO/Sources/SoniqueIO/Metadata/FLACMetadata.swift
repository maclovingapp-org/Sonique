import Foundation
import SoniqueCore

/// Reads and rewrites the FLAC metadata section (VORBIS_COMMENT and PICTURE blocks).
enum FLACMetadata {
    struct Block {
        var type: UInt8
        var body: Data
    }

    /// Metadata blocks and the byte offset of the first audio frame.
    static func blocks(_ url: URL) -> (blocks: [Block], audioOffset: UInt64)? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var start: UInt64 = 0
        guard var head = try? h.read(upToCount: 10) else { return nil }
        // Skip a (non-standard) leading ID3v2 tag.
        let id3 = ID3Reader.tagSize(head)
        if id3 > 0 {
            start = UInt64(id3)
            try? h.seek(toOffset: start)
            head = (try? h.read(upToCount: 4)) ?? Data()
        }
        guard head.prefix(4) == Data("fLaC".utf8) else { return nil }
        var pos = start + 4
        var out: [Block] = []
        while out.count < 1000 {
            try? h.seek(toOffset: pos)
            guard let bh = try? h.read(upToCount: 4), bh.count == 4 else { return nil }
            var r = ByteReader(bh)
            let flags = r.u8()
            let length = Int(r.u24be())
            let body = (try? h.read(upToCount: length)) ?? Data()
            guard body.count == length else { return nil }
            out.append(Block(type: flags & 0x7F, body: body))
            pos += 4 + UInt64(length)
            if flags & 0x80 != 0 { break }
        }
        return (out, pos)
    }

    static func read(_ url: URL) -> (ProjectMetadata, [ChapterMark]) {
        guard let (blocks, _) = blocks(url) else { return (ProjectMetadata(), []) }
        var m = ProjectMetadata()
        var chapters: [ChapterMark] = []
        for b in blocks {
            if b.type == 4, let parsed = VorbisComments.parse(b.body) {
                let (meta, ch) = VorbisComments.metadata(from: parsed.comments)
                let art = m.artwork
                m = meta
                if m.artwork == nil { m.artwork = art }
                chapters = ch
            } else if b.type == 6, m.artwork == nil {
                m.artwork = FLACPicture.decode(b.body)
            }
        }
        return (m, chapters)
    }

    /// Replaces comment/picture/padding blocks, keeping STREAMINFO, SEEKTABLE, APPLICATION and CUESHEET.
    static func write(to url: URL, metadata m: ProjectMetadata, chapters: [ChapterMark]) throws {
        guard let (old, audioOffset) = blocks(url) else { throw SoniqueIOError.corrupt("not a FLAC stream") }
        var kept = old.filter { [0, 2, 3, 5].contains($0.type) }
        let comments = VorbisComments.fields(for: m, chapters: chapters, includeArtwork: false)
        kept.append(Block(type: 4, body: VorbisComments.encode(vendor: "Sonique (Core Audio FLAC)", comments: comments)))
        if let art = m.artwork, !art.isEmpty { kept.append(Block(type: 6, body: FLACPicture.encode(art))) }
        kept.append(Block(type: 1, body: Data(count: 4096)))
        var w = ByteWriter()
        w.bytes(Data("fLaC".utf8))
        for (i, b) in kept.enumerated() {
            w.u8((i == kept.count - 1 ? 0x80 : 0) | b.type)
            w.u24be(UInt32(b.body.count))
            w.bytes(b.body)
        }
        let tmp = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString.prefix(6)).tmp")
        guard FileManager.default.createFile(atPath: tmp.path, contents: w.data) else { throw SoniqueIOError.writeFailed(tmp.lastPathComponent) }
        do {
            let out = try FileHandle(forWritingTo: tmp)
            let input = try FileHandle(forReadingFrom: url)
            defer {
                try? out.close()
                try? input.close()
            }
            try out.seekToEnd()
            try input.seek(toOffset: audioOffset)
            while let d = try input.read(upToCount: 4 << 20), !d.isEmpty { try out.write(contentsOf: d) }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }
}
