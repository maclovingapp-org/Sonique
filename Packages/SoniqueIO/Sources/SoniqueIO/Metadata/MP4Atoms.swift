import Foundation

/// An ISO-BMFF / QuickTime atom held in memory. Containers keep parsed children; leaves keep payload.
struct MP4Atom {
    var type: String
    /// Leaf payload (everything after the 8/16-byte header), or the full-box prefix of a container (e.g. `meta`).
    var payload: Data
    var children: [MP4Atom]?

    init(_ type: String, payload: Data = Data(), children: [MP4Atom]? = nil) {
        self.type = type
        self.payload = payload
        self.children = children
    }

    static let containers: Set<String> = ["moov", "trak", "mdia", "minf", "stbl", "udta", "edts", "dinf", "tref", "meta", "gmhd", "moof", "traf", "mvex"]

    func child(_ t: String) -> MP4Atom? { children?.first { $0.type == t } }

    /// First descendant at `path` (e.g. ["mdia", "minf", "stbl", "stco"]).
    func find(_ path: [String]) -> MP4Atom? {
        guard let first = path.first else { return self }
        return child(first)?.find(Array(path.dropFirst()))
    }

    func all(_ t: String) -> [MP4Atom] { children?.filter { $0.type == t } ?? [] }

    /// Serialized size including the header.
    var size: Int { 8 + payload.count + (children?.reduce(0) { $0 + $1.size } ?? 0) }

    func serialized() -> Data {
        var w = ByteWriter(capacity: size)
        w.u32be(UInt32(size))
        w.fourCC(type)
        w.bytes(payload)
        for c in children ?? [] { w.bytes(c.serialized()) }
        return w.data
    }

    /// Parses atoms from `data` (a container body).
    static func parse(_ data: Data) -> [MP4Atom] { parse(data, depth: 0) }

    /// Real files nest about 8 levels; a file built to nest thousands would exhaust the stack.
    private static let maximumDepth = 32

    private static func parse(_ data: Data, depth: Int) -> [MP4Atom] {
        guard depth < maximumDepth else { return [] }
        var out: [MP4Atom] = []
        var r = ByteReader(data)
        while r.remaining >= 8 {
            let start = r.offset
            var size = UInt64(r.u32be())
            let type = r.fourCC()
            var header = 8
            if size == 1 {
                size = r.u64be()
                header = 16
            } else if size == 0 {
                size = UInt64(data.count - start)
            }
            guard size >= UInt64(header), size <= UInt64(data.count - start) else { break }
            r.seek(start)
            r.skip(header)
            let body = r.bytes(Int(size) - header)
            if containers.contains(type) {
                var prefix = Data()
                var inner = body
                // `meta` is a full box in ISO files but a plain container in some QuickTime files.
                if type == "meta", body.count >= 8, String(decoding: body.subdata(in: body.startIndex + 4..<body.startIndex + 8), as: UTF8.self) != "hdlr" {
                    prefix = body.prefix(4)
                    inner = body.subdata(in: body.startIndex + 4..<body.endIndex)
                }
                if type == "tref" {
                    out.append(MP4Atom(type, payload: Data(), children: parseLeaves(inner, depth: depth + 1)))
                } else {
                    out.append(MP4Atom(type, payload: Data(prefix), children: parse(inner, depth: depth + 1)))
                }
            } else {
                out.append(MP4Atom(type, payload: body))
            }
        }
        return out
    }

    private static func parseLeaves(_ data: Data, depth: Int) -> [MP4Atom] {
        parse(data, depth: depth).map { MP4Atom($0.type, payload: $0.children.map { cs in cs.reduce(Data()) { $0 + $1.serialized() } } ?? $0.payload) }
    }
}

/// Location of a top-level atom in a file.
struct MP4TopLevelAtom {
    var type: String
    var offset: UInt64
    var headerSize: Int
    var size: UInt64
}

enum MP4File {
    /// Scans top-level atoms (reads headers only).
    static func topLevel(_ url: URL) -> [MP4TopLevelAtom] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        let fileSize = (try? h.seekToEnd()) ?? 0
        var out: [MP4TopLevelAtom] = []
        var pos: UInt64 = 0
        while pos + 8 <= fileSize, out.count < 1000 {
            try? h.seek(toOffset: pos)
            guard let head = try? h.read(upToCount: 16), head.count >= 8 else { break }
            var r = ByteReader(head)
            var size = UInt64(r.u32be())
            let type = r.fourCC()
            var header = 8
            if size == 1 {
                size = r.u64be()
                header = 16
            } else if size == 0 {
                size = fileSize - pos
            }
            guard size >= UInt64(header) else { break }
            out.append(MP4TopLevelAtom(type: type, offset: pos, headerSize: header, size: min(size, fileSize - pos)))
            guard size <= fileSize - pos else { break }
            pos += size
        }
        return out
    }

    /// The parsed `moov` atom.
    static func moov(_ url: URL) -> MP4Atom? {
        guard let loc = topLevel(url).first(where: { $0.type == "moov" }), loc.size < 512 << 20,
              let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        try? h.seek(toOffset: loc.offset)
        guard let d = try? h.read(upToCount: Int(loc.size)) else { return nil }
        return MP4Atom.parse(d).first
    }

    static func readBytes(_ url: URL, offset: UInt64, count: Int) -> Data {
        guard let h = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? h.close() }
        try? h.seek(toOffset: offset)
        return (try? h.read(upToCount: count)) ?? Data()
    }
}

/// Sample-table helpers shared by the reader and writer.
enum MP4SampleTable {
    /// Chunk offsets from `stco` / `co64`.
    static func chunkOffsets(_ stbl: MP4Atom) -> [UInt64] {
        if let stco = stbl.child("stco") {
            var r = ByteReader(stco.payload, offset: 4)
            let n = Int(r.u32be())
            return (0..<min(n, r.remaining / 4)).map { _ in UInt64(r.u32be()) }
        }
        if let co64 = stbl.child("co64") {
            var r = ByteReader(co64.payload, offset: 4)
            let n = Int(r.u32be())
            return (0..<min(n, r.remaining / 8)).map { _ in r.u64be() }
        }
        return []
    }

    /// Replacement chunk-offset atom (co64 when any offset needs it).
    static func offsetAtom(_ offsets: [UInt64]) -> MP4Atom {
        var w = ByteWriter()
        w.u32be(0)
        w.u32be(UInt32(offsets.count))
        if offsets.contains(where: { $0 > UInt64(UInt32.max) }) {
            for o in offsets { w.u64be(o) }
            return MP4Atom("co64", payload: w.data)
        }
        for o in offsets { w.u32be(UInt32(o)) }
        return MP4Atom("stco", payload: w.data)
    }

    /// Byte offset and size of every sample (needs stsz, stsc and stco/co64).
    static func sampleLocations(_ stbl: MP4Atom) -> [(offset: UInt64, size: Int)] {
        guard let stsz = stbl.child("stsz"), let stsc = stbl.child("stsc") else { return [] }
        var zr = ByteReader(stsz.payload, offset: 4)
        let fixed = Int(zr.u32be())
        let count = Int(zr.u32be())
        guard count < 1_000_000, fixed != 0 || count <= zr.remaining / 4 else { return [] }
        let sizes = fixed != 0 ? [Int](repeating: fixed, count: count) : (0..<count).map { _ in Int(zr.u32be()) }
        var cr = ByteReader(stsc.payload, offset: 4)
        let entryCount = min(Int(cr.u32be()), cr.remaining / 12)
        let entries = (0..<entryCount).map { _ in (first: Int(cr.u32be()), perChunk: Int(cr.u32be()), sdi: cr.u32be()) }
        let offsets = chunkOffsets(stbl)
        var out: [(UInt64, Int)] = []
        var sample = 0
        // Entries are in chunk order, so one pass over them serves every chunk.
        var entry = -1
        for (ci, chunkOffset) in offsets.enumerated() {
            guard sample < sizes.count else { break }
            while entry + 1 < entries.count, entries[entry + 1].first <= ci + 1 { entry += 1 }
            let perChunk = entry >= 0 ? entries[entry].perChunk : 0
            var pos = chunkOffset
            for _ in 0..<min(perChunk, sizes.count - sample) {
                out.append((pos, sizes[sample]))
                pos = pos.addingReportingOverflow(UInt64(sizes[sample])).partialValue
                sample += 1
            }
        }
        return out
    }

    /// Per-sample durations from `stts`.
    static func durations(_ stbl: MP4Atom) -> [Int64] {
        guard let stts = stbl.child("stts") else { return [] }
        var r = ByteReader(stts.payload, offset: 4)
        var out: [Int64] = []
        for _ in 0..<Int(r.u32be()) {
            let n = Int(r.u32be())
            let d = Int64(r.u32be())
            if r.overrun || out.count + n > 1_000_000 { break }
            out.append(contentsOf: repeatElement(d, count: n))
        }
        return out
    }
}
