import Foundation
import SoniqueCore
import SoniqueDSP

/// Maps a decoded Audacity project document onto Sonique's model, copying sample blocks into the store.
struct AudacityProjectConverter {
    let db: AudacityDatabase
    let store: BlockStore

    static let trackColors: [TrackColor] = [.blue, .indigo, .green, .graphite]
    static let clipColors: [ClipColor] = [.track, .indigo, .green, .graphite]

    func convert(_ root: AudacityElement) throws -> Project {
        let rate = root.double("rate") ?? 44_100
        var project = Project(sampleRate: rate)
        var pendingLeft: AudacityElement?
        for element in root.children {
            switch element.name {
            case "tags":
                project.metadata = metadata(element)
            case "wavetrack":
                // A linked track starts a stereo pair: the next wavetrack is its right channel.
                if let left = pendingLeft {
                    pendingLeft = nil
                    project.tracks.append(try audioTrack([left, element], index: project.tracks.count))
                } else if (element.int("linked") ?? 0) != 0 {
                    pendingLeft = element
                } else {
                    project.tracks.append(try audioTrack([element], index: project.tracks.count))
                }
            case "labeltrack":
                project.tracks.append(labelTrack(element))
            case "timetrack":
                project.tracks.append(timeTrack(element))
            default:
                break
            }
        }
        if let left = pendingLeft { project.tracks.append(try audioTrack([left], index: project.tracks.count)) }
        try project.validate()
        return project
    }

    private func metadata(_ tags: AudacityElement) -> ProjectMetadata {
        var m = ProjectMetadata()
        for tag in tags.all("tag") {
            let name = tag.string("name") ?? ""
            let value = tag.string("value") ?? ""
            switch name.uppercased() {
            case "TITLE": m.title = value
            case "ARTIST": m.artist = value
            case "ALBUM": m.album = value
            case "TRACKNUMBER": m.trackNumber = value
            case "YEAR": m.year = value
            case "GENRE": m.genre = value
            case "COMMENTS": m.comments = value
            case "COPYRIGHT": m.copyright = value
            case "COMPOSER": m.composer = value
            case "ALBUMARTIST", "ALBUM ARTIST": m.albumArtist = value
            default: if !name.isEmpty { m.custom[name] = value }
            }
        }
        return m
    }

    private func audioTrack(_ channels: [AudacityElement], index: Int) throws -> Track {
        let first = channels[0]
        var track = Track.audio(name: first.string("name") ?? "Audio \(index + 1)", channels: channels.count)
        let colorIndex = Int(first.int("colorindex") ?? 0)
        track.color = Self.trackColors[max(0, min(colorIndex, Self.trackColors.count - 1))]
        let gain = first.double("gain") ?? first.double("volume") ?? 1
        track.gainDB = max(-60, min(12, 20 * log10(max(gain, 1e-3))))
        track.pan = max(-1, min(1, first.double("pan") ?? 0))
        track.isMuted = first.bool("mute")
        track.isSoloed = first.bool("solo")
        let rate = first.double("rate") ?? 44_100
        guard rate >= 1, rate <= 10_000_000 else { throw SoniqueIOError.corrupt("invalid sample rate") }
        let clipLists = channels.map { $0.all("waveclip") }
        let clipCount = clipLists.map(\.count).min() ?? 0
        for i in 0..<clipCount {
            let clipElements = clipLists.map { $0[i] }
            track.clips.append(try clip(clipElements, rate: rate))
        }
        return track
    }

    private func clip(_ elements: [AudacityElement], rate: Double) throws -> Clip {
        let e = elements[0]
        let offset = e.double("offset") ?? 0
        let trimLeft = max(0, e.double("trimLeft") ?? 0)
        let trimRight = max(0, e.double("trimRight") ?? 0)
        let stretch = (e.double("clipStretchRatio") ?? 1) > 0 ? (e.double("clipStretchRatio") ?? 1) : 1
        var sequences: [SampleSequence] = []
        for element in elements {
            guard let seq = element.first("sequence") else { throw AudacityProjectImport.ImportError.noProjectDocument }
            sequences.append(try sequence(seq))
        }
        let length = sequences.map(\.length).min() ?? 0
        sequences = sequences.map { $0.slice(from: 0, count: length) }
        let colorIndex = Int(e.int("colorindex") ?? 0)
        var c = Clip(name: e.string("name") ?? "", start: offset + trimLeft, sampleRate: rate, channels: sequences,
                     color: Self.clipColors[max(0, min(colorIndex, Self.clipColors.count - 1))])
        c.stretch = stretch
        c.pitchCents = e.double("centShift") ?? 0
        let secondsPerSample = c.timelineSecondsPerSample
        c.trimStart = Int64(min(Double(length), (trimLeft / secondsPerSample).rounded()))
        c.trimEnd = Int64(min(Double(length - c.trimStart), (trimRight / secondsPerSample).rounded()))
        c.start = offset + Double(c.trimStart) * secondsPerSample
        if let env = e.first("envelope") {
            let points = env.all("controlpoint").compactMap { p -> EnvelopePoint? in
                guard let t = p.double("t"), let v = p.double("val") else { return nil }
                return EnvelopePoint(time: t, value: v)
            }
            c.envelope = Envelope(points: points, defaultValue: 1)
        }
        return c
    }

    /// Streams an Audacity `<sequence>` into the block store.
    private func sequence(_ seq: AudacityElement) throws -> SampleSequence {
        let writer = SequenceWriter(store: store)
        let total = seq.int("numsamples") ?? 0
        let blocks = seq.all("waveblock")
        for (i, b) in blocks.enumerated() {
            try Task.checkCancellation()
            let start = b.int("start") ?? 0
            let nextStart = i + 1 < blocks.count ? (blocks[i + 1].int("start") ?? total) : total
            let expected = Int(max(0, nextStart.subtractingReportingOverflow(start).partialValue))
            let id = b.int("blockid") ?? 0
            if id <= 0 {
                // Negative IDs are silent blocks whose length is the magnitude of the ID.
                let silent = id < 0 ? id.magnitude : UInt64(expected)
                // One block holds under a million samples in Audacity; allow plenty more, but not a file's worth of garbage.
                guard silent <= UInt64(Int32.max) else { throw SoniqueIOError.corrupt("impossible silent block") }
                try appendSilence(writer, Int(silent))
                continue
            }
            var samples = try db.samples(block: id)
            if expected > 0, samples.count > expected { samples.removeLast(samples.count - expected) }
            try writer.append(samples)
        }
        return try writer.finish()
    }

    private func appendSilence(_ writer: SequenceWriter, _ n: Int) throws {
        let zeros = [Float](repeating: 0, count: min(n, 65_536))
        var left = n
        while left > 0 {
            let k = min(left, zeros.count)
            try zeros.withUnsafeBufferPointer { try writer.append(UnsafeBufferPointer(rebasing: $0[0..<k])) }
            left -= k
        }
    }

    private func labelTrack(_ e: AudacityElement) -> Track {
        var track = Track.labels(name: e.string("name") ?? "Labels")
        track.labels = e.all("label").map { l in
            var label = Label(start: l.double("t") ?? 0, end: l.double("t1"), text: l.string("title") ?? "")
            if let lo = l.double("selLow"), lo >= 0 { label.lowHz = lo }
            if let hi = l.double("selHigh"), hi >= 0 { label.highHz = hi }
            return label
        }
        return track
    }

    private func timeTrack(_ e: AudacityElement) -> Track {
        var track = Track.time()
        if let name = e.string("name") { track.name = name }
        let log = e.bool("interpolatelog")
        let points = e.first("envelope")?.all("controlpoint").compactMap { p -> EnvelopePoint? in
            guard let t = p.double("t"), let v = p.double("val") else { return nil }
            return EnvelopePoint(time: t, value: v * 100)
        } ?? []
        track.timeEnvelope = Envelope(points: points, defaultValue: 100, interpolation: log ? .logarithmic : .linear,
                                      minValue: (e.double("rangelower") ?? 0.1) * 100, maxValue: (e.double("rangeupper") ?? 10) * 100)
        return track
    }
}
