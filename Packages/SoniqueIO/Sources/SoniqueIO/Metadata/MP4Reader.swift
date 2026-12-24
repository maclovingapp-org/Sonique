import Foundation
import SoniqueCore

/// Reads iTunes metadata (`ilst`), chapters (QuickTime chapter track or Nero `chpl`) and track
/// layout from MP4/M4A/M4B/MOV files.
enum MP4Reader {
    static var textKeys: [(String, WritableKeyPath<ProjectMetadata, String>)] { [
        ("©nam", \.title), ("©ART", \.artist), ("©alb", \.album), ("aART", \.albumArtist), ("©day", \.year),
        ("©gen", \.genre), ("©cmt", \.comments), ("cprt", \.copyright), ("©wrt", \.composer),
    ] }

    static func metadata(_ moov: MP4Atom) -> ProjectMetadata {
        var m = ProjectMetadata()
        guard let ilst = moov.find(["udta", "meta", "ilst"]) ?? moov.find(["meta", "ilst"]) else { return m }
        for item in MP4Atom.parse(ilst.payload) {
            let inner = item.children ?? MP4Atom.parse(item.payload)
            let dataAtoms = inner.filter { $0.type == "data" }
            guard let data = dataAtoms.first, data.payload.count >= 8 else { continue }
            let value = data.payload.subdata(in: data.payload.startIndex + 8..<data.payload.endIndex)
            let string = String(decoding: value, as: UTF8.self)
            if let kp = textKeys.first(where: { $0.0 == item.type })?.1 {
                m[keyPath: kp] = string
                continue
            }
            switch item.type {
            case "trkn":
                var r = ByteReader(value, offset: 2)
                let n = r.u16be()
                let total = r.u16be()
                if !r.overrun, n > 0 { m.trackNumber = total > 0 ? "\(n)/\(total)" : "\(n)" }
            case "gnre":
                var r = ByteReader(value)
                let g = Int(r.u16be())
                if g > 0, let name = ID3Genres.name(g - 1) { m.genre = name }
            case "covr":
                if m.artwork == nil, !value.isEmpty { m.artwork = value }
            case "----":
                let name = inner.first { $0.type == "name" }.map { String(decoding: $0.payload.dropFirst(4), as: UTF8.self) } ?? ""
                if !name.isEmpty { m.custom[name] = string }
            default:
                break
            }
        }
        return m
    }

    /// Chapters from a QuickTime chapter text track, else from Nero `chpl`.
    static func chapters(_ moov: MP4Atom, url: URL, duration: Double) -> [ChapterMark] {
        let traks = moov.all("trak")
        let chapterIDs = Set(traks.compactMap { $0.find(["tref", "chap"]) }.flatMap { atom -> [UInt32] in
            var r = ByteReader(atom.payload)
            return (0..<(atom.payload.count / 4)).map { _ in r.u32be() }
        })
        for trak in traks where chapterIDs.contains(trackID(trak)) {
            guard let stbl = trak.find(["mdia", "minf", "stbl"]), let mdhd = trak.find(["mdia", "mdhd"]) else { continue }
            let (timescale, _) = mediaTimescale(mdhd)
            guard timescale > 0 else { continue }
            let locations = MP4SampleTable.sampleLocations(stbl)
            let durations = MP4SampleTable.durations(stbl)
            var t: Int64 = 0
            var out: [ChapterMark] = []
            // A chapter title is a short text sample; more or longer ones mean a damaged table.
            for (i, loc) in locations.prefix(10_000).enumerated() {
                let d = i < durations.count ? durations[i] : 0
                let sample = MP4File.readBytes(url, offset: loc.offset, count: min(loc.size, 65_537))
                let start = Double(t) / Double(timescale)
                out.append(ChapterMark(start: start, end: start + Double(d) / Double(timescale), title: textSample(sample)))
                t += d
            }
            if !out.isEmpty { return out }
        }
        if let chpl = moov.find(["udta", "chpl"]) { return nero(chpl.payload, duration: duration) }
        return []
    }

    static func textSample(_ d: Data) -> String {
        var r = ByteReader(d)
        let n = Int(r.u16be())
        let body = r.bytes(n)
        if body.starts(with: [0xFE, 0xFF]) || body.starts(with: [0xFF, 0xFE]) {
            return String(data: body, encoding: .utf16) ?? ""
        }
        return String(decoding: body, as: UTF8.self)
    }

    static func nero(_ d: Data, duration: Double) -> [ChapterMark] {
        var r = ByteReader(d)
        let version = r.u8()
        r.skip(3)
        if version == 1 { r.skip(4) }
        let count = Int(r.u8())
        var starts: [(Double, String)] = []
        for _ in 0..<count {
            let t = Double(r.u64be()) / 10_000_000
            let n = Int(r.u8())
            let title = String(decoding: r.bytes(n), as: UTF8.self)
            if r.overrun { break }
            starts.append((t, title))
        }
        return starts.enumerated().map { i, s in
            ChapterMark(start: s.0, end: i + 1 < starts.count ? starts[i + 1].0 : max(duration, s.0), title: s.1)
        }
    }

    static func trackID(_ trak: MP4Atom) -> UInt32 {
        guard let tkhd = trak.child("tkhd") else { return 0 }
        var r = ByteReader(tkhd.payload)
        let version = r.u8()
        r.skip(3 + (version == 1 ? 16 : 8))
        return r.u32be()
    }

    static func handlerType(_ trak: MP4Atom) -> String {
        guard let hdlr = trak.find(["mdia", "hdlr"]) else { return "" }
        var r = ByteReader(hdlr.payload, offset: 8)
        return r.fourCC()
    }

    static func mediaTimescale(_ mdhd: MP4Atom) -> (UInt32, UInt64) {
        var r = ByteReader(mdhd.payload)
        let version = r.u8()
        r.skip(3)
        if version == 1 {
            r.skip(16)
            return (r.u32be(), r.u64be())
        }
        r.skip(8)
        return (r.u32be(), UInt64(r.u32be()))
    }

    /// Movie timescale and duration from `mvhd`.
    static func movieDuration(_ moov: MP4Atom) -> Double {
        guard let mvhd = moov.child("mvhd") else { return 0 }
        let (ts, d) = mediaTimescale(mvhd)
        return ts > 0 ? Double(d) / Double(ts) : 0
    }

    /// Probe of the first sound track of a movie/MP4 container (sync, no AVFoundation).
    static func probe(_ url: URL) -> AudioFileInfo? {
        guard let moov = MP4File.moov(url) else { return nil }
        let traks = moov.all("trak")
        let hasVideo = traks.contains { handlerType($0) == "vide" }
        guard let sound = traks.first(where: { handlerType($0) == "soun" }),
              let mdhd = sound.find(["mdia", "mdhd"]), let stsd = sound.find(["mdia", "minf", "stbl", "stsd"]) else { return nil }
        let (timescale, mediaDuration) = mediaTimescale(mdhd)
        var r = ByteReader(stsd.payload, offset: 8)
        _ = r.u32be()
        let codec = r.fourCC()
        r.skip(6 + 2 + 2 + 2 + 4)
        let channels = Int(r.u16be())
        let bits = Int(r.u16be())
        r.skip(4)
        let rate = Double(r.u32be() >> 16)
        let sampleRate = rate > 0 ? rate : Double(timescale)
        let seconds = timescale > 0 ? Double(mediaDuration) / Double(timescale) : 0
        let names = ["mp4a": "AAC", "alac": "Apple Lossless", "ac-3": "AC-3", "ec-3": "E-AC-3", "lpcm": "Linear PCM",
                     "sowt": "Linear PCM", "twos": "Linear PCM", "fLaC": "FLAC", "Opus": "Opus", ".mp3": "MP3", "samr": "AMR"]
        let lossless = ["alac", "lpcm", "sowt", "twos", "fLaC", "in24", "in32", "fl32", "fl64"].contains(codec)
        return AudioFileInfo(url: url, formatName: url.pathExtension.lowercased() == "mov" ? "QuickTime Movie" : "MPEG-4",
                             codecName: names[codec] ?? codec, sampleRate: sampleRate, channelCount: max(channels, 1),
                             frameCount: Int64(min((seconds * sampleRate).rounded(), 1e15)), bitDepth: lossless ? bits : nil,
                             isLossless: lossless, hasVideo: hasVideo, metadata: metadata(moov),
                             chapters: chapters(moov, url: url, duration: seconds))
    }
}
