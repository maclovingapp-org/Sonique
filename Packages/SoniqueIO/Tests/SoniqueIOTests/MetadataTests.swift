import AVFoundation
import Foundation
import SoniqueCore
import Testing
@testable import SoniqueIO

@Suite struct MetadataTests {
    static let formats: [ExportFormat] = [.wav, .aiff, .caf, .flac, .alac, .aac, .mp3, .ogg, .opus]

    @Test(arguments: formats)
    func metadataReadsBack(_ format: ExportFormat) throws {
        guard format.isAvailable else { return }
        let dir = try Fixture.directory()
        var s = ExportSettings.defaults(for: format)
        s.sampleRate = 48_000
        let tone = Fixture.sine(440, rate: 48_000, count: 24_000)
        let url = try Fixture.export([tone, tone], rate: 48_000, settings: s, to: dir.appending(path: "m.\(format.fileExtension)"),
                                     metadata: Fixture.metadata)
        let m = MetadataIO.read(from: url)
        let expected = Fixture.metadata
        #expect(m.title == expected.title, "\(format)")
        #expect(m.artist == expected.artist, "\(format)")
        #expect(m.album == expected.album, "\(format)")
        #expect(m.year == expected.year, "\(format)")
        #expect(m.genre == expected.genre, "\(format)")
        #expect(m.comments == expected.comments, "\(format)")
        if format.supportsArtwork {
            #expect(m.artwork == expected.artwork, "\(format) artwork")
        }
        // Probing carries the same metadata.
        #expect(try AudioImport.probe(url).metadata.title == expected.title)
    }

    static let chapters = [
        ChapterMark(start: 0, end: 0.5, title: "Intro"),
        ChapterMark(start: 0.5, end: 1.25, title: "Verse — ünïcode"),
        ChapterMark(start: 1.25, end: 2, title: "Outro"),
    ]

    @Test(arguments: [ExportFormat.aac, .alac, .mp3, .ogg, .opus, .flac])
    func chaptersReadBack(_ format: ExportFormat) throws {
        guard format.isAvailable else { return }
        let dir = try Fixture.directory()
        var s = ExportSettings.defaults(for: format)
        s.sampleRate = 48_000
        let tone = Fixture.sine(440, rate: 48_000, count: 96_000)
        let url = try Fixture.export([tone], rate: 48_000, settings: s, to: dir.appending(path: "c.\(format.fileExtension)"),
                                     metadata: Fixture.metadata, chapters: Self.chapters)
        let read = MetadataIO.chapters(from: url)
        #expect(read.map(\.title) == Self.chapters.map(\.title), "\(format)")
        for (a, b) in zip(read, Self.chapters) {
            #expect(abs(a.start - b.start) < 0.002, "\(format) \(a) vs \(b)")
        }
        let info = try AudioImport.probe(url)
        #expect(info.chapters.count == 3)
        #expect(abs((info.chapters.last?.end ?? 0) - 2) < 0.05)
    }

    @Test(arguments: [ExportFormat.aac, .alac])
    func m4aChaptersReadBackThroughAVFoundation(_ format: ExportFormat) async throws {
        let dir = try Fixture.directory()
        var s = ExportSettings.defaults(for: format)
        s.sampleRate = 48_000
        let tone = Fixture.sine(440, rate: 48_000, count: 96_000)
        let url = try Fixture.export([tone, tone], rate: 48_000, settings: s, to: dir.appending(path: "av.m4a"),
                                     metadata: Fixture.metadata, chapters: Self.chapters)
        let asset = AVURLAsset(url: url)
        let groups = try await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: ["en", "und"])
        #expect(groups.count == 3)
        var titles: [String] = []
        for g in groups {
            let item = AVMetadataItem.metadataItems(from: g.items, filteredByIdentifier: .commonIdentifierTitle).first
            titles.append((try await item?.load(.stringValue)) ?? "")
        }
        #expect(titles == Self.chapters.map(\.title))
        #expect(abs(groups[1].timeRange.start.seconds - 0.5) < 0.002)
        // iTunes metadata is visible to AVFoundation too.
        let common = try await asset.load(.commonMetadata)
        let title = try await AVMetadataItem.metadataItems(from: common, filteredByIdentifier: .commonIdentifierTitle).first?.load(.stringValue)
        #expect(title == Fixture.metadata.title)
        let artwork = try await AVMetadataItem.metadataItems(from: common, filteredByIdentifier: .commonIdentifierArtwork).first?.load(.dataValue)
        #expect(artwork == Fixture.artwork)
        // And the audio still decodes correctly after the rewrite.
        let store = try BlockStore.temporary()
        let (_, out) = try await Fixture.importAll(url, store: store)
        #expect(Fixture.alignedCorrelation(tone, out[0], maxLag: 64).corr > 0.98)
    }

    @Test func id3v1AndV23Parsing() {
        var v1 = Data("TAG".utf8)
        func field(_ s: String, _ n: Int) -> Data { Data(s.utf8.prefix(n)) + Data(count: n - min(n, s.utf8.count)) }
        v1 += field("Old Title", 30) + field("Old Artist", 30) + field("Old Album", 30) + field("1999", 4)
        v1 += field("A comment", 28) + Data([0, 7]) + Data([17])
        let m = ID3Reader.parseV1(v1)
        #expect(m?.title == "Old Title")
        #expect(m?.trackNumber == "7")
        #expect(m?.genre == "Rock")

        // ID3v2.3 with a UTF-16 title and a "(13)" genre.
        func frame23(_ id: String, _ body: Data) -> Data {
            var w = Data(id.utf8)
            let n = UInt32(body.count).bigEndian
            w += withUnsafeBytes(of: n) { Data($0) } + Data([0, 0]) + body
            return w
        }
        let title = Data([1, 0xFF, 0xFE]) + "Zoë".data(using: .utf16LittleEndian).unsafelyUnwrapped + Data([0, 0])
        let frames = frame23("TIT2", title) + frame23("TCON", Data([0]) + Data("(13)".utf8)) + frame23("TYER", Data([0]) + Data("2001".utf8))
        let size = frames.count
        let header = Data("ID3".utf8) + Data([3, 0, 0]) + Data(ID3Writer.syncsafe(size))
        let v2 = ID3Reader.parseV2(header + frames)
        #expect(v2?.metadata.title == "Zoë")
        #expect(v2?.metadata.genre == "Pop")
        #expect(v2?.metadata.year == "2001")
    }

    @Test func standardGenresAreComplete() {
        #expect(MetadataIO.standardGenres.count == 192)
        #expect(MetadataIO.standardGenres.contains("Podcast"))
        #expect(ID3Genres.resolve("(17)") == "Rock")
    }

    @Test func bwfAndInfoChunksWritten() throws {
        let dir = try Fixture.directory()
        var s = ExportSettings(format: .wav, sampleRate: 48_000, channelCount: 1)
        s.pcmFormat = .int16
        var meta = Fixture.metadata
        meta.custom["BWF:Originator"] = "Sonique QA"
        let url = try Fixture.export([Fixture.sine(100, rate: 48_000, count: 480)], rate: 48_000, settings: s,
                                     to: dir.appending(path: "bwf.wav"), metadata: meta)
        let ids = RIFFMetadata.chunks(url).map(\.id)
        #expect(ids.contains("bext") && ids.contains("LIST") && ids.contains("id3 ") && ids.contains("data"))
        let read = MetadataIO.read(from: url)
        #expect(read.custom["BWF:Originator"] == "Sonique QA")
    }

    @Test func podcastChapterJSON() throws {
        let data = ChapterExport.podcastJSON(Self.chapters, title: "Episode 1")
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(obj?["version"] as? String == "1.2.0")
        #expect(obj?["title"] as? String == "Episode 1")
        let list = obj?["chapters"] as? [[String: Any]]
        #expect(list?.count == 3)
        #expect(list?[1]["startTime"] as? Double == 0.5)
        #expect(list?[1]["title"] as? String == "Verse — ünïcode")
    }

    @Test func chaptersFromLabels() {
        let labels = [Label(start: 0, text: "A"), Label(start: 10, end: 20, text: "B"), Label(start: 30, text: "C")]
        let c = ChapterMark.fromLabels(labels, duration: 40)
        #expect(c.map(\.end) == [10, 20, 40])
    }
}
