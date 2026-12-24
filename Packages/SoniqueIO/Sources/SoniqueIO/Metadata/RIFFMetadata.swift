import Foundation
import SoniqueCore

/// A chunk located in a RIFF/RF64/AIFF file (header already consumed).
struct ChunkLocation {
    var id: String
    var offset: UInt64
    var size: UInt64
}

/// Walks top-level chunks of RIFF/RF64 (little-endian) and AIFF (big-endian) files without
/// reading the audio payload, and parses/creates the metadata chunks.
enum RIFFMetadata {
    static func chunks(_ url: URL) -> [ChunkLocation] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        guard let header = try? h.read(upToCount: 12), header.count == 12 else { return [] }
        var hr = ByteReader(header)
        let magic = hr.fourCC()
        let bigEndian = magic == "FORM"
        guard ["RIFF", "RF64", "BW64", "FORM"].contains(magic) else { return [] }
        let fileSize = (try? h.seekToEnd()) ?? 0
        var out: [ChunkLocation] = []
        var pos: UInt64 = 12
        var ds64DataSize: UInt64?
        while pos + 8 <= fileSize, out.count < 10_000 {
            try? h.seek(toOffset: pos)
            guard let ch = try? h.read(upToCount: 8), ch.count == 8 else { break }
            var r = ByteReader(ch)
            let id = r.fourCC()
            var size = UInt64(bigEndian ? r.u32be() : r.u32le())
            if id == "ds64", let body = try? h.read(upToCount: 16), body.count == 16 {
                var br = ByteReader(body)
                _ = br.u64le()
                ds64DataSize = br.u64le()
            }
            if id == "data", size == 0xFFFF_FFFF, let real = ds64DataSize { size = real }
            out.append(ChunkLocation(id: id, offset: pos + 8, size: size))
            // The size comes from the file (64 bits wide in RF64): stop rather than add past the end.
            guard size <= fileSize - pos - 8 else { break }
            pos += 8 + size + (size & 1)
        }
        return out
    }

    static func read(_ url: URL, _ chunk: ChunkLocation, limit: Int = 64 << 20) -> Data {
        guard chunk.size <= UInt64(limit), let h = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? h.close() }
        try? h.seek(toOffset: chunk.offset)
        return (try? h.read(upToCount: Int(chunk.size))) ?? Data()
    }

    // MARK: Reading

    static var infoKeys: [(String, WritableKeyPath<ProjectMetadata, String>)] { [
        ("INAM", \.title), ("IART", \.artist), ("IPRD", \.album), ("ICRD", \.year), ("IGNR", \.genre),
        ("ICMT", \.comments), ("ICOP", \.copyright), ("ITRK", \.trackNumber), ("IMUS", \.composer),
    ] }

    /// Metadata from a WAV/RF64 or AIFF file's chunks (INFO, bext, id3, NAME/AUTH/ANNO/(c)).
    static func metadata(_ url: URL) -> (ProjectMetadata, [ChapterMark]) {
        var m = ProjectMetadata()
        var chapters: [ChapterMark] = []
        let list = chunks(url)
        for c in list {
            switch c.id {
            case "LIST":
                let d = read(url, c)
                guard d.count >= 4, d.prefix(4) == Data("INFO".utf8) else { continue }
                var r = ByteReader(d, offset: 4)
                while r.remaining >= 8 {
                    let key = r.fourCC()
                    let n = Int(r.u32le())
                    let value = Text.decodeCString(r.bytes(n))
                    if n & 1 == 1 { r.skip(1) }
                    if let kp = infoKeys.first(where: { $0.0 == key })?.1 { m[keyPath: kp] = value } else if !value.isEmpty { m.custom["RIFF:" + key] = value }
                }
            case "bext":
                let d = read(url, c)
                guard d.count >= 602 else { continue }
                var r = ByteReader(d)
                let description = r.fixedString(256)
                let originator = r.fixedString(32)
                let reference = r.fixedString(32)
                let date = r.fixedString(10)
                let time = r.fixedString(8)
                if m.comments.isEmpty { m.comments = description }
                if !originator.isEmpty { m.custom["BWF:Originator"] = originator }
                if !reference.isEmpty { m.custom["BWF:OriginatorReference"] = reference }
                if !date.isEmpty { m.custom["BWF:OriginationDate"] = date }
                if !time.isEmpty { m.custom["BWF:OriginationTime"] = time }
            case "NAME": m.title = Text.decodeCString(read(url, c))
            case "AUTH": m.artist = Text.decodeCString(read(url, c))
            case "(c) ": m.copyright = Text.decodeCString(read(url, c))
            case "ANNO": m.comments = Text.decodeCString(read(url, c))
            default: break
            }
        }
        // ID3 chunk values take precedence (they carry artwork and chapters).
        if let c = list.first(where: { $0.id == "id3 " || $0.id == "ID3 " }), let id3 = ID3Reader.parseV2(read(url, c)) {
            m = merge(m, id3.metadata)
            chapters = id3.chapters
        }
        return (m, chapters)
    }

    static func merge(_ base: ProjectMetadata, _ top: ProjectMetadata) -> ProjectMetadata {
        var m = base
        let keys: [WritableKeyPath<ProjectMetadata, String>] = [\.title, \.artist, \.album, \.albumArtist, \.trackNumber, \.year, \.genre, \.comments, \.copyright, \.composer]
        for k in keys where !top[keyPath: k].isEmpty { m[keyPath: k] = top[keyPath: k] }
        if let a = top.artwork { m.artwork = a }
        for (k, v) in top.custom { m.custom[k] = v }
        return m
    }

    // MARK: Writing

    /// `LIST`/`INFO` chunk payload (without the chunk header), or empty.
    static func infoList(_ m: ProjectMetadata) -> Data {
        var w = ByteWriter()
        w.fourCC("INFO")
        var any = false
        for (key, kp) in infoKeys {
            let v = m[keyPath: kp]
            guard !v.isEmpty else { continue }
            any = true
            var bytes = Data(v.utf8)
            bytes.append(0)
            w.fourCC(key)
            w.u32le(UInt32(bytes.count))
            w.bytes(bytes)
            if bytes.count & 1 == 1 { w.u8(0) }
        }
        w.fourCC("ISFT")
        w.u32le(8)
        w.bytes(Data("Sonique".utf8) + Data([0]))
        return any ? w.data : Data()
    }

    /// BWF `bext` chunk payload (version 1, no coding history).
    static func bext(_ m: ProjectMetadata, date: Date = Date()) -> Data {
        var w = ByteWriter(capacity: 602)
        w.fixedString(m.comments.isEmpty ? m.title : m.comments, length: 256)
        w.fixedString(m.custom["BWF:Originator"] ?? "Sonique", length: 32)
        w.fixedString(m.custom["BWF:OriginatorReference"] ?? "", length: 32)
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd"
        w.fixedString(m.custom["BWF:OriginationDate"] ?? df.string(from: date), length: 10)
        df.dateFormat = "HH:mm:ss"
        w.fixedString(m.custom["BWF:OriginationTime"] ?? df.string(from: date), length: 8)
        w.u64le(0) // time reference
        w.u16le(1) // version
        w.zeros(64) // UMID
        w.zeros(10) // loudness fields (unset)
        w.zeros(180)
        return w.data
    }

    /// AIFF text chunks (NAME, AUTH, (c) , ANNO) as complete chunks.
    static func aiffTextChunks(_ m: ProjectMetadata) -> Data {
        var w = ByteWriter()
        for (id, value) in [("NAME", m.title), ("AUTH", m.artist), ("(c) ", m.copyright), ("ANNO", m.comments)] where !value.isEmpty {
            let bytes = Data(value.utf8)
            w.fourCC(id)
            w.u32be(UInt32(bytes.count))
            w.bytes(bytes)
            if bytes.count & 1 == 1 { w.u8(0) }
        }
        return w.data
    }
}
