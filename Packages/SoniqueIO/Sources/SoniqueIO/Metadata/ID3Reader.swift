import Foundation
import SoniqueCore

/// Reads ID3v2.2/2.3/2.4 (incl. APIC, COMM, TXXX, CHAP/CTOC) and ID3v1/1.1 tags.
enum ID3Reader {
    struct Result {
        var metadata = ProjectMetadata()
        var chapters: [ChapterMark] = []
    }

    /// Total size in bytes of an ID3v2 tag at the start of `d` (header + body + footer), or 0.
    static func tagSize(_ d: Data) -> Int {
        guard d.count >= 10, d.starts(with: Array("ID3".utf8)) else { return 0 }
        let b = [UInt8](d.prefix(10))
        let body = syncsafe(b[6], b[7], b[8], b[9])
        return 10 + body + (b[5] & 0x10 != 0 ? 10 : 0)
    }

    static func syncsafe(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> Int {
        (Int(a & 0x7F) << 21) | (Int(b & 0x7F) << 14) | (Int(c & 0x7F) << 7) | Int(d & 0x7F)
    }

    /// Removes unsynchronisation (0xFF 0x00 → 0xFF).
    static func deunsync(_ d: Data) -> Data {
        var out = Data(capacity: d.count)
        var prevFF = false
        for byte in d {
            if prevFF && byte == 0 {
                prevFF = false
                continue
            }
            out.append(byte)
            prevFF = byte == 0xFF
        }
        return out
    }

    /// Parses an ID3v2 tag starting at the beginning of `d`.
    static func parseV2(_ d: Data) -> Result? {
        let size = tagSize(d)
        guard size > 10, d.count >= min(size, d.count) else { return nil }
        let bytes = [UInt8](d.prefix(10))
        let major = Int(bytes[3])
        guard (2...4).contains(major) else { return nil }
        let flags = bytes[5]
        var body = d.subdata(in: d.startIndex + 10..<(d.startIndex + min(size, d.count)))
        if flags & 0x80 != 0 && major < 4 { body = deunsync(body) }
        var r = ByteReader(body)
        if flags & 0x40 != 0 {
            // Extended header: v2.3 size excludes itself; v2.4 size is syncsafe and includes itself.
            if major == 3 {
                r.skip(Int(r.u32be()))
            } else if major == 4 {
                let b = [r.u8(), r.u8(), r.u8(), r.u8()]
                r.skip(syncsafe(b[0], b[1], b[2], b[3]) - 4)
            }
        }
        var frames: [(String, Data)] = []
        while r.remaining >= (major == 2 ? 6 : 10) {
            let id: String
            let frameSize: Int
            var frameFlags: UInt16 = 0
            if major == 2 {
                id = String(decoding: r.bytes(3), as: UTF8.self)
                frameSize = Int(r.u24be())
            } else {
                id = String(decoding: r.bytes(4), as: UTF8.self)
                let s = [r.u8(), r.u8(), r.u8(), r.u8()]
                frameSize = major == 4 ? syncsafe(s[0], s[1], s[2], s[3]) : (Int(s[0]) << 24 | Int(s[1]) << 16 | Int(s[2]) << 8 | Int(s[3]))
                frameFlags = r.u16be()
            }
            guard id.first.map({ $0.isLetter || $0.isNumber }) == true, frameSize > 0, frameSize <= r.remaining else { break }
            var payload = r.bytes(frameSize)
            if major == 4 {
                if frameFlags & 0x000C != 0 { continue } // compressed or encrypted
                if frameFlags & 0x0002 != 0 { payload = deunsync(payload) }
                if frameFlags & 0x0001 != 0, payload.count >= 4 { payload = payload.subdata(in: payload.startIndex + 4..<payload.endIndex) }
            } else if major == 3, frameFlags & 0x00C0 != 0 {
                continue
            }
            frames.append((id, payload))
        }
        var result = Result()
        apply(frames, major: major, into: &result)
        return result
    }

    private static func apply(_ frames: [(String, Data)], major: Int, into result: inout Result) {
        var m = result.metadata
        var chapters: [ChapterMark] = []
        for (id, payload) in frames {
            switch id {
            case "TIT2", "TT2": m.title = text(payload)
            case "TPE1", "TP1": m.artist = text(payload)
            case "TALB", "TAL": m.album = text(payload)
            case "TPE2", "TP2": m.albumArtist = text(payload)
            case "TRCK", "TRK": m.trackNumber = text(payload)
            case "TDRC", "TYER", "TYE": if m.year.isEmpty || id == "TDRC" { m.year = text(payload) }
            case "TCON", "TCO": m.genre = ID3Genres.resolve(text(payload))
            case "TCOP", "TCR": m.copyright = text(payload)
            case "TCOM", "TCM": m.composer = text(payload)
            case "COMM", "COM":
                let (desc, value) = comment(payload)
                if desc.isEmpty || m.comments.isEmpty { m.comments = value }
            case "TXXX", "TXX":
                let (desc, value) = userText(payload)
                if !desc.isEmpty { m.custom[desc] = value }
            case "APIC": if m.artwork == nil { m.artwork = picture(payload, v22: false) }
            case "PIC": if m.artwork == nil { m.artwork = picture(payload, v22: true) }
            case "CHAP": if let c = chapter(payload, major: major) { chapters.append(c) }
            default: break
            }
        }
        result.metadata = m
        result.chapters = chapters.sorted { $0.start < $1.start }
    }

    // MARK: Frame decoders

    /// Decodes a string in ID3 text encoding `enc`.
    static func decode(_ d: Data, encoding enc: UInt8) -> String {
        let s: String?
        switch enc {
        case 1:
            s = String(data: d, encoding: .utf16)
        case 2:
            s = String(data: d, encoding: .utf16BigEndian)
        case 3:
            s = String(data: d, encoding: .utf8)
        default:
            s = String(data: d, encoding: .isoLatin1)
        }
        return (s ?? "").replacingOccurrences(of: "\u{0}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Splits at the encoding-appropriate terminator; returns (head, rest).
    static func splitTerminated(_ d: Data, encoding enc: UInt8) -> (Data, Data) {
        let bytes = [UInt8](d)
        let wide = enc == 1 || enc == 2
        var i = 0
        while i < bytes.count {
            if wide {
                if i + 1 < bytes.count, bytes[i] == 0, bytes[i + 1] == 0 { return (Data(bytes[0..<i]), Data(bytes[(i + 2)...])) }
                i += 2
            } else {
                if bytes[i] == 0 { return (Data(bytes[0..<i]), Data(bytes[(i + 1)...])) }
                i += 1
            }
        }
        return (d, Data())
    }

    static func text(_ payload: Data) -> String {
        guard let enc = payload.first else { return "" }
        let body = payload.dropFirst()
        // v2.4 multi-value text: keep the first value.
        let (first, _) = splitTerminated(Data(body), encoding: enc)
        return decode(first.isEmpty ? Data(body) : first, encoding: enc)
    }

    static func comment(_ payload: Data) -> (String, String) {
        guard payload.count >= 4, let enc = payload.first else { return ("", "") }
        let rest = payload.subdata(in: payload.startIndex + 4..<payload.endIndex)
        let (desc, value) = splitTerminated(rest, encoding: enc)
        return (decode(desc, encoding: enc), decode(value, encoding: enc))
    }

    static func userText(_ payload: Data) -> (String, String) {
        guard let enc = payload.first else { return ("", "") }
        let (desc, value) = splitTerminated(Data(payload.dropFirst()), encoding: enc)
        return (decode(desc, encoding: enc), decode(value, encoding: enc))
    }

    static func picture(_ payload: Data, v22: Bool) -> Data? {
        guard let enc = payload.first else { return nil }
        var rest = Data(payload.dropFirst())
        if v22 {
            rest = rest.count > 3 ? rest.subdata(in: rest.startIndex + 3..<rest.endIndex) : Data()
        } else {
            rest = splitTerminated(rest, encoding: 0).1
        }
        guard !rest.isEmpty else { return nil }
        rest = Data(rest.dropFirst()) // picture type
        let image = splitTerminated(rest, encoding: enc).1
        return image.isEmpty ? nil : image
    }

    static func chapter(_ payload: Data, major: Int) -> ChapterMark? {
        let (_, rest) = splitTerminated(payload, encoding: 0)
        var r = ByteReader(rest)
        let startMS = r.u32be()
        let endMS = r.u32be()
        r.skip(8)
        guard !r.overrun else { return nil }
        var title = ""
        var sub = ByteReader(rest, offset: r.offset)
        while sub.remaining >= 10 {
            let id = String(decoding: sub.bytes(4), as: UTF8.self)
            let s = [sub.u8(), sub.u8(), sub.u8(), sub.u8()]
            let size = major == 4 ? syncsafe(s[0], s[1], s[2], s[3]) : (Int(s[0]) << 24 | Int(s[1]) << 16 | Int(s[2]) << 8 | Int(s[3]))
            _ = sub.u16be()
            guard size > 0, size <= sub.remaining else { break }
            let body = sub.bytes(size)
            if id == "TIT2" { title = text(body) }
        }
        return ChapterMark(start: Double(startMS) / 1000, end: Double(endMS) / 1000, title: title)
    }

    // MARK: ID3v1

    /// Parses an ID3v1/1.1 tag from the last 128 bytes of a file.
    static func parseV1(_ tail: Data) -> ProjectMetadata? {
        guard tail.count >= 128 else { return nil }
        let t = tail.suffix(128)
        guard t.starts(with: Array("TAG".utf8)) else { return nil }
        var r = ByteReader(Data(t), offset: 3)
        func field(_ n: Int) -> String {
            let d = r.bytes(n)
            let cut = d.firstIndex(of: 0).map { d[d.startIndex..<$0] } ?? d[...]
            return (String(data: Data(cut), encoding: .isoLatin1) ?? "").trimmingCharacters(in: .whitespaces)
        }
        var m = ProjectMetadata()
        m.title = field(30)
        m.artist = field(30)
        m.album = field(30)
        m.year = field(4)
        let commentBytes = [UInt8](Data(t).subdata(in: 97..<127))
        if commentBytes[28] == 0, commentBytes[29] != 0 {
            m.comments = field(28)
            m.trackNumber = String(commentBytes[29])
        } else {
            m.comments = field(30)
        }
        let g = Int(Data(t)[127])
        if let name = ID3Genres.name(g) { m.genre = name }
        return m
    }
}
