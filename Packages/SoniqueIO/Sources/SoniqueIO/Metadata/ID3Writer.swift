import Foundation
import SoniqueCore

/// Writes ID3v2.4 tags (UTF-8 text, COMM, TXXX, APIC artwork, CTOC/CHAP chapters).
enum ID3Writer {
    /// A complete ID3v2.4 tag, or empty data when there is nothing to write.
    static func tag(_ m: ProjectMetadata, chapters: [ChapterMark] = [], padding: Int = 0) -> Data {
        var frames = Data()
        func add(_ id: String, _ body: Data) { frames.append(frame(id, body)) }
        func textFrame(_ id: String, _ value: String) {
            guard !value.isEmpty else { return }
            add(id, Data([3]) + Data(value.utf8))
        }
        textFrame("TIT2", m.title)
        textFrame("TPE1", m.artist)
        textFrame("TALB", m.album)
        textFrame("TPE2", m.albumArtist)
        textFrame("TRCK", m.trackNumber)
        textFrame("TDRC", m.year)
        textFrame("TCON", m.genre)
        textFrame("TCOP", m.copyright)
        textFrame("TCOM", m.composer)
        if !m.comments.isEmpty {
            add("COMM", Data([3]) + Data("eng".utf8) + Data([0]) + Data(m.comments.utf8))
        }
        for (k, v) in m.custom.sorted(by: { $0.key < $1.key }) where !v.isEmpty {
            add("TXXX", Data([3]) + Data(k.utf8) + Data([0]) + Data(v.utf8))
        }
        if let art = m.artwork, !art.isEmpty {
            add("APIC", Data([0]) + Text.latin1(FLACPicture.mimeType(art)) + Data([0, 3, 0]) + art)
        }
        if !chapters.isEmpty {
            let ids = chapters.indices.map { "chp\($0)" }
            var toc = Text.latin1("toc") + Data([0, 0x03, UInt8(min(chapters.count, 255))])
            for id in ids.prefix(255) { toc.append(Text.latin1(id) + Data([0])) }
            add("CTOC", toc)
            for (i, c) in chapters.enumerated() {
                var w = ByteWriter()
                w.bytes(Text.latin1(ids[i]))
                w.u8(0)
                w.u32be(UInt32(max(0, (c.start * 1000).rounded())))
                w.u32be(UInt32(max(0, (c.end * 1000).rounded())))
                w.u32be(0xFFFF_FFFF)
                w.u32be(0xFFFF_FFFF)
                if !c.title.isEmpty { w.bytes(frame("TIT2", Data([3]) + Data(c.title.utf8))) }
                add("CHAP", w.data)
            }
        }
        guard !frames.isEmpty else { return Data() }
        var w = ByteWriter()
        w.bytes(Array("ID3".utf8))
        w.u8(4)
        w.u8(0)
        w.u8(0)
        w.bytes(syncsafe(frames.count + padding))
        w.bytes(frames)
        w.zeros(padding)
        return w.data
    }

    static func frame(_ id: String, _ body: Data) -> Data {
        var w = ByteWriter()
        w.fourCC(id)
        w.bytes(syncsafe(body.count))
        w.u16be(0)
        w.bytes(body)
        return w.data
    }

    static func syncsafe(_ n: Int) -> [UInt8] {
        [UInt8((n >> 21) & 0x7F), UInt8((n >> 14) & 0x7F), UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)]
    }
}
