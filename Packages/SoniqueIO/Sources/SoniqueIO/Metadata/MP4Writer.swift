import Foundation
import SoniqueCore

/// Rewrites an M4A written by Core Audio to add iTunes metadata (`ilst`, artwork) and chapters
/// (a QuickTime chapter text track referenced by `tref/chap`, plus a Nero `chpl` for other players).
enum MP4Writer {
    static func apply(to url: URL, metadata m: ProjectMetadata, chapters: [ChapterMark]) throws {
        let top = MP4File.topLevel(url)
        guard top.contains(where: { $0.type == "moov" }), var moov = MP4File.moov(url) else {
            throw SoniqueIOError.corrupt("MP4 without a movie atom")
        }
        let duration = MP4Reader.movieDuration(moov)
        // New layout: every non-moov atom in order, then the chapter-text mdat, then the new moov.
        var newOffsets: [UInt64: UInt64] = [:]
        var pos: UInt64 = 0
        for a in top where a.type != "moov" {
            newOffsets[a.offset] = pos
            pos += a.size
        }
        func remap(_ o: UInt64) -> UInt64 {
            for a in top where a.type != "moov" && o >= a.offset && o < a.offset + a.size {
                return o - a.offset + (newOffsets[a.offset] ?? a.offset)
            }
            return o
        }
        for i in (moov.children ?? []).indices where moov.children?[i].type == "trak" {
            guard var trak = moov.children?[i] else { continue }
            relocate(&trak, remap)
            moov.children?[i] = trak
        }
        let normalized = normalize(chapters, duration: duration)
        var chapterMdat = Data()
        if !normalized.isEmpty {
            let samples = normalized.map(textSample)
            var w = ByteWriter()
            let payload = samples.reduce(Data(), +)
            w.u32be(UInt32(8 + payload.count))
            w.fourCC("mdat")
            w.bytes(payload)
            chapterMdat = w.data
            addChapterTrack(&moov, chapters: normalized, sampleSizes: samples.map(\.count), dataOffset: pos + 8)
        }
        setUserData(&moov, metadata: m, chapters: normalized)

        let tmp = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString.prefix(6)).tmp")
        guard FileManager.default.createFile(atPath: tmp.path, contents: nil) else { throw SoniqueIOError.writeFailed(tmp.lastPathComponent) }
        do {
            let out = try FileHandle(forWritingTo: tmp)
            let input = try FileHandle(forReadingFrom: url)
            defer {
                try? out.close()
                try? input.close()
            }
            for a in top where a.type != "moov" {
                try input.seek(toOffset: a.offset)
                var left = a.size
                while left > 0 {
                    let n = Int(min(left, 4 << 20))
                    guard let d = try input.read(upToCount: n), !d.isEmpty else { break }
                    try out.write(contentsOf: d)
                    left -= UInt64(d.count)
                }
            }
            try out.write(contentsOf: chapterMdat)
            try out.write(contentsOf: moov.serialized())
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    /// Chapters sorted, clamped, and starting at zero (a leading untitled chapter fills any gap).
    static func normalize(_ chapters: [ChapterMark], duration: Double) -> [ChapterMark] {
        var cs = chapters.sorted { $0.start < $1.start }.filter { duration <= 0 || $0.start < duration }
        guard !cs.isEmpty else { return [] }
        if cs[0].start > 0.0005 { cs.insert(ChapterMark(start: 0, end: cs[0].start, title: ""), at: 0) }
        for i in cs.indices { cs[i].end = i + 1 < cs.count ? cs[i + 1].start : max(duration, cs[i].start + 0.001) }
        return cs
    }

    private static func relocate(_ atom: inout MP4Atom, _ remap: (UInt64) -> UInt64) {
        guard var children = atom.children else { return }
        for i in children.indices {
            if children[i].type == "stbl" {
                let stbl = children[i]
                let offsets = MP4SampleTable.chunkOffsets(stbl).map(remap)
                var kids = stbl.children ?? []
                if let idx = kids.firstIndex(where: { $0.type == "stco" || $0.type == "co64" }) {
                    kids[idx] = MP4SampleTable.offsetAtom(offsets)
                }
                children[i].children = kids
            } else {
                relocate(&children[i], remap)
            }
        }
        atom.children = children
    }

    private static func textSample(_ c: ChapterMark) -> Data {
        var w = ByteWriter()
        let title = Data(c.title.utf8)
        w.u16be(UInt16(min(title.count, 65_535)))
        w.bytes(title.prefix(65_535))
        w.u32be(12)
        w.fourCC("encd")
        w.u32be(0x0000_0100) // UTF-8
        return w.data
    }

    private static func fullBox(_ type: String, _ body: (inout ByteWriter) -> Void) -> MP4Atom {
        var w = ByteWriter()
        w.u32be(0)
        body(&w)
        return MP4Atom(type, payload: w.data)
    }

    private static func addChapterTrack(_ moov: inout MP4Atom, chapters: [ChapterMark], sampleSizes: [Int], dataOffset: UInt64) {
        let traks = moov.all("trak")
        let newID = (traks.map(MP4Reader.trackID).max() ?? 0) + 1
        let timescale: UInt32 = 1000
        let durations = chapters.map { UInt32(max(1, (($0.end - $0.start) * 1000).rounded())) }
        let total = durations.reduce(0, +)
        let movieScale = moov.child("mvhd").map { MP4Reader.mediaTimescale($0).0 } ?? 1000
        let trackDuration = UInt32(Double(total) / 1000 * Double(max(movieScale, 1)))

        let tkhd = MP4Atom("tkhd", payload: {
            var w = ByteWriter()
            w.u32be(0x0000_0000) // version 0, disabled (not presented)
            w.u32be(0); w.u32be(0)
            w.u32be(newID); w.u32be(0)
            w.u32be(trackDuration)
            w.zeros(8); w.u16be(0); w.u16be(0); w.u16be(0); w.u16be(0)
            for v: UInt32 in [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000] { w.u32be(v) }
            w.u32be(0); w.u32be(0)
            return w.data
        }())
        let mdhd = fullBox("mdhd") { w in
            w.u32be(0); w.u32be(0); w.u32be(timescale); w.u32be(total)
            w.u16be(0x55C4); w.u16be(0) // "und"
        }
        let hdlr = fullBox("hdlr") { w in
            w.u32be(0); w.fourCC("text"); w.zeros(12)
            w.bytes(Data("Chapters".utf8)); w.u8(0)
        }
        let gmin = fullBox("gmin") { w in
            w.u16be(0x40); w.u16be(0x8000); w.u16be(0x8000); w.u16be(0x8000); w.u16be(0); w.u16be(0)
        }
        var textMatrix = ByteWriter()
        for v: UInt32 in [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000] { textMatrix.u32be(v) }
        let gmhd = MP4Atom("gmhd", children: [gmin, MP4Atom("text", payload: textMatrix.data)])
        let dref = fullBox("dref") { w in
            w.u32be(1); w.u32be(12); w.fourCC("url "); w.u32be(1)
        }
        let stsd = fullBox("stsd") { w in
            var e = ByteWriter()
            e.zeros(6); e.u16be(1)
            e.u32be(0); e.u32be(0) // display flags, justification
            e.u16be(0); e.u16be(0); e.u16be(0) // background colour
            e.zeros(8) // default text box
            e.zeros(8) // reserved
            e.u16be(0); e.u8(0); e.u8(0); e.u16be(0) // font number, face, reserved
            e.u16be(0); e.u16be(0); e.u16be(0) // foreground colour
            e.u8(0) // empty font name
            w.u32be(1)
            w.u32be(UInt32(8 + e.count)); w.fourCC("text"); w.bytes(e.data)
        }
        let stts = fullBox("stts") { w in
            w.u32be(UInt32(durations.count))
            for d in durations { w.u32be(1); w.u32be(d) }
        }
        let stsz = fullBox("stsz") { w in
            w.u32be(0); w.u32be(UInt32(sampleSizes.count))
            for s in sampleSizes { w.u32be(UInt32(s)) }
        }
        let stsc = fullBox("stsc") { w in
            w.u32be(1); w.u32be(1); w.u32be(UInt32(sampleSizes.count)); w.u32be(1)
        }
        let stbl = MP4Atom("stbl", children: [stsd, stts, stsc, stsz, MP4SampleTable.offsetAtom([dataOffset])])
        let minf = MP4Atom("minf", children: [gmhd, MP4Atom("dinf", children: [dref]), stbl])
        let trak = MP4Atom("trak", children: [tkhd, MP4Atom("mdia", children: [mdhd, hdlr, minf])])

        // Reference the chapter track from every sound track.
        var ref = ByteWriter()
        ref.u32be(newID)
        for i in (moov.children ?? []).indices where moov.children?[i].type == "trak" {
            guard var t = moov.children?[i], MP4Reader.handlerType(t) == "soun" else { continue }
            var kids = (t.children ?? []).filter { $0.type != "tref" }
            let tref = MP4Atom("tref", children: [MP4Atom("chap", payload: ref.data)])
            kids.insert(tref, at: min(1, kids.count))
            t.children = kids
            moov.children?[i] = t
        }
        moov.children?.append(trak)
        // Bump mvhd.next_track_ID.
        if let i = moov.children?.firstIndex(where: { $0.type == "mvhd" }), var p = moov.children?[i].payload, p.count >= 4 {
            let nextOffset = p.count - 4
            withUnsafeBytes(of: (newID + 1).bigEndian) { p.replaceSubrange(p.startIndex + nextOffset..<p.startIndex + nextOffset + 4, with: $0) }
            moov.children?[i].payload = p
        }
    }

    private static func dataAtom(type: UInt32, _ value: Data) -> MP4Atom {
        var w = ByteWriter()
        w.u32be(type)
        w.u32be(0)
        w.bytes(value)
        return MP4Atom("data", payload: w.data)
    }

    /// iTunes metadata items (`ilst` children).
    static func items(_ m: ProjectMetadata) -> [MP4Atom] {
        var items: [MP4Atom] = []
        for (key, kp) in MP4Reader.textKeys where !m[keyPath: kp].isEmpty {
            items.append(MP4Atom(key, children: [dataAtom(type: 1, Data(m[keyPath: kp].utf8))]))
        }
        let parts = m.trackNumber.split(separator: "/").compactMap { UInt16($0.trimmingCharacters(in: .whitespaces)) }
        if let n = parts.first {
            var w = ByteWriter()
            w.u16be(0); w.u16be(n); w.u16be(parts.count > 1 ? parts[1] : 0); w.u16be(0)
            items.append(MP4Atom("trkn", children: [dataAtom(type: 0, w.data)]))
        }
        if let art = m.artwork, !art.isEmpty {
            items.append(MP4Atom("covr", children: [dataAtom(type: FLACPicture.mimeType(art) == "image/png" ? 14 : 13, art)]))
        }
        for (k, v) in m.custom.sorted(by: { $0.key < $1.key }) where !v.isEmpty {
            items.append(MP4Atom("----", children: [
                MP4Atom("mean", payload: Data(count: 4) + Data("com.apple.iTunes".utf8)),
                MP4Atom("name", payload: Data(count: 4) + Data(k.utf8)),
                dataAtom(type: 1, Data(v.utf8)),
            ]))
        }
        return items
    }

    private static func setUserData(_ moov: inout MP4Atom, metadata m: ProjectMetadata, chapters: [ChapterMark]) {
        var udta = moov.child("udta") ?? MP4Atom("udta", children: [])
        var kids = (udta.children ?? []).filter { $0.type != "meta" && $0.type != "chpl" }
        let ilstItems = items(m)
        if !ilstItems.isEmpty {
            let hdlr = fullBox("hdlr") { w in
                w.u32be(0); w.fourCC("mdir"); w.fourCC("appl"); w.u32be(0); w.u32be(0); w.u8(0)
            }
            let ilst = MP4Atom("ilst", payload: ilstItems.reduce(Data()) { $0 + $1.serialized() })
            kids.append(MP4Atom("meta", payload: Data(count: 4), children: [hdlr, ilst]))
        }
        if !chapters.isEmpty {
            var w = ByteWriter()
            w.u8(1); w.zeros(3); w.u32be(0)
            w.u8(UInt8(min(chapters.count, 255)))
            for c in chapters.prefix(255) {
                w.u64be(UInt64(max(0, c.start * 10_000_000).rounded()))
                let t = Data(c.title.utf8).prefix(255)
                w.u8(UInt8(t.count))
                w.bytes(t)
            }
            kids.append(MP4Atom("chpl", payload: w.data))
        }
        udta.children = kids
        var moovKids = (moov.children ?? []).filter { $0.type != "udta" }
        if !kids.isEmpty { moovKids.append(udta) }
        moov.children = moovKids
    }
}
