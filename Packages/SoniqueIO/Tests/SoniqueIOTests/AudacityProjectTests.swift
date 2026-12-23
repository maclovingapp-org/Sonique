import Foundation
import SoniqueCore
import SQLite3
import Testing
@testable import SoniqueIO

/// Builds `.aup3` fixtures: SQLite schema as Audacity 3.x creates it, the project document encoded with
/// our `AudacityBinaryXML.Encoder`, and sample blocks in Audacity's storage formats.
final class AUP3FixtureWriter {
    private var db: OpaquePointer?
    private var nextBlock: Int64 = 1

    init(url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw SoniqueIOError.writeFailed("sqlite open") }
        try exec("""
        PRAGMA application_id = \(AudacityProjectImport.applicationID);
        PRAGMA user_version = 50659328;
        CREATE TABLE project (id INTEGER PRIMARY KEY, dict BLOB, doc BLOB);
        CREATE TABLE autosave (id INTEGER PRIMARY KEY, dict BLOB, doc BLOB);
        CREATE TABLE sampleblocks (blockid INTEGER PRIMARY KEY AUTOINCREMENT, sampleformat INTEGER, summin REAL, summax REAL,
                                   sumrms REAL, summary256 BLOB, summary64k BLOB, samples BLOB);
        """)
    }

    deinit { sqlite3_close(db) }

    func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw SoniqueIOError.writeFailed(String(cString: sqlite3_errmsg(db))) }
    }

    private func insert(_ sql: String, blobs: [Data], int: Int64? = nil) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw SoniqueIOError.writeFailed("prepare") }
        defer { sqlite3_finalize(stmt) }
        var index: Int32 = 1
        if let int {
            sqlite3_bind_int64(stmt, index, int)
            index += 1
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for b in blobs {
            _ = b.withUnsafeBytes { sqlite3_bind_blob(stmt, index, $0.baseAddress, Int32(b.count), transient) }
            index += 1
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw SoniqueIOError.writeFailed(String(cString: sqlite3_errmsg(db))) }
    }

    /// Stores a block in the given Audacity sample format; returns its block ID.
    func block(_ samples: [Float], format: Int64) throws -> Int64 {
        var bytes = Data()
        for s in samples {
            switch format {
            case AudacityProjectImport.int16Format:
                withUnsafeBytes(of: Int16((Double(s) * 32768).rounded()).littleEndian) { bytes.append(contentsOf: $0) }
            case AudacityProjectImport.int24Format:
                withUnsafeBytes(of: Int32((Double(s) * 8_388_608).rounded()).littleEndian) { bytes.append(contentsOf: $0) }
            default:
                withUnsafeBytes(of: s.bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
            }
        }
        let id = nextBlock
        nextBlock += 1
        try insert("INSERT INTO sampleblocks (blockid, sampleformat, summin, summax, sumrms, summary256, summary64k, samples) VALUES (?1, \(format), 0, 0, 0, x'', x'', ?2);",
                   blobs: [bytes], int: id)
        return id
    }

    func document(_ encoder: AudacityBinaryXML.Encoder, table: String = "project") throws {
        try insert("INSERT INTO \(table) (id, dict, doc) VALUES (1, ?1, ?2);", blobs: [encoder.dict.data, encoder.doc.data])
    }
}

@Suite struct AudacityProjectTests {
    static let rate = 44_100.0

    struct Expected {
        var stereo: [[Float]]
        var mono: [Float]
    }

    /// Writes a project with a stereo float track (two clips, silent block, trims, envelope),
    /// a mono track mixing int16 and int24 blocks, a label track and a time track.
    static func makeFixture(at url: URL) throws -> Expected {
        let w = try AUP3FixtureWriter(url: url)
        let fmtFloat = AudacityProjectImport.floatFormat
        let l1 = Fixture.noise(count: 1000, seed: 11, amplitude: 0.7), l2 = Fixture.noise(count: 10_000, seed: 12, amplitude: 0.7)
        let r1 = Fixture.noise(count: 1000, seed: 13, amplitude: 0.5), r2 = Fixture.noise(count: 10_000, seed: 14, amplitude: 0.5)
        let ids = [try w.block(l1, format: fmtFloat), try w.block(l2, format: fmtFloat), try w.block(r1, format: fmtFloat), try w.block(r2, format: fmtFloat)]
        let m16 = Fixture.quantized(Fixture.noise(count: 3000, seed: 15, amplitude: 0.9), bits: 16)
        let m24 = Fixture.quantized(Fixture.noise(count: 2000, seed: 16, amplitude: 0.9), bits: 24)
        let b16 = try w.block(m16, format: AudacityProjectImport.int16Format)
        let b24 = try w.block(m24, format: AudacityProjectImport.int24Format)

        var e = AudacityBinaryXML.Encoder()
        e.header()
        e.start("project")
        e.attr("xmlns", "http://audacity.sourceforge.net/xml/")
        e.attr("version", "1.3.0")
        e.attr("audacityversion", "3.7.4")
        e.attr("rate", double: rate)
        e.start("tags")
        for (k, v) in [("TITLE", "Fixture Song"), ("ARTIST", "Audacity User"), ("GENRE", "Podcast"), ("Custom Key", "Custom Value")] {
            e.start("tag")
            e.attr("name", k)
            e.attr("value", v)
            e.end("tag")
        }
        e.end("tags")
        for (channel, blocks) in [(0, [ids[0], ids[1]]), (1, [ids[2], ids[3]])] {
            e.start("wavetrack")
            e.attr("name", "Stereo Music")
            e.attr("isSelected", bool: false)
            e.attr("channel", int: Int32(channel))
            e.attr("linked", int: channel == 0 ? 3 : 0)
            e.attr("mute", bool: false)
            e.attr("solo", bool: true)
            e.attr("rate", double: rate)
            e.attr("gain", double: 0.5)
            e.attr("pan", double: -0.25)
            e.attr("sampleformat", long: Int32(fmtFloat))
            e.attr("colorindex", int: 2)
            e.start("waveclip")
            e.attr("offset", double: 1.0)
            e.attr("trimLeft", double: 0.1)
            e.attr("trimRight", double: 0.05)
            e.attr("centShift", int: 0)
            e.attr("pitchAndSpeedPreset", long: 0)
            e.attr("rawAudioTempo", double: 0)
            e.attr("clipStretchRatio", double: 1)
            e.attr("name", "Clip A")
            e.start("sequence")
            e.attr("maxsamples", sizeT: 262_144)
            e.attr("sampleformat", sizeT: UInt32(fmtFloat))
            e.attr("effectivesampleformat", sizeT: UInt32(fmtFloat))
            e.attr("numsamples", longLong: 11_500)
            for (start, id) in [(Int64(0), blocks[0]), (1000, -500), (1500, blocks[1])] {
                e.start("waveblock")
                e.attr("start", longLong: start)
                e.attr("blockid", longLong: id)
                e.end("waveblock")
            }
            e.end("sequence")
            e.start("envelope")
            e.attr("numpoints", sizeT: 2)
            for (t, v) in [(0.2, 1.0), (0.25, 0.5)] {
                e.start("controlpoint")
                e.attr("t", double: t, digits: 12)
                e.attr("val", double: v, digits: 12)
                e.end("controlpoint")
            }
            e.end("envelope")
            e.end("waveclip")
            e.end("wavetrack")
        }
        e.start("wavetrack")
        e.attr("name", "Mono Voice")
        e.attr("channel", int: 2)
        e.attr("linked", int: 0)
        e.attr("mute", bool: true)
        e.attr("solo", bool: false)
        e.attr("rate", double: rate)
        e.attr("gain", double: 1)
        e.attr("pan", double: 0)
        e.start("waveclip")
        e.attr("offset", double: 3.5)
        e.attr("trimLeft", double: 0)
        e.attr("trimRight", double: 0)
        e.attr("name", "Voice")
        e.start("sequence")
        e.attr("numsamples", longLong: 5000)
        for (start, id) in [(Int64(0), b16), (3000, b24)] {
            e.start("waveblock")
            e.attr("start", longLong: start)
            e.attr("blockid", longLong: id)
            e.end("waveblock")
        }
        e.end("sequence")
        e.end("waveclip")
        e.end("wavetrack")
        e.start("labeltrack")
        e.attr("name", "Chapters")
        e.attr("numlabels", int: 2)
        e.start("label")
        e.attr("t", double: 0.5, digits: 10)
        e.attr("t1", double: 0.5, digits: 10)
        e.attr("title", "Point")
        e.end("label")
        e.start("label")
        e.attr("t", double: 1, digits: 10)
        e.attr("t1", double: 2, digits: 10)
        e.attr("selLow", double: 200, digits: 10)
        e.attr("selHigh", double: 4000, digits: 10)
        e.attr("title", "Région")
        e.end("label")
        e.end("labeltrack")
        e.start("timetrack")
        e.attr("name", "Time Track")
        e.attr("rangelower", double: 0.5, digits: 12)
        e.attr("rangeupper", double: 2, digits: 12)
        e.attr("displaylog", bool: false)
        e.attr("interpolatelog", bool: true)
        e.start("envelope")
        e.start("controlpoint")
        e.attr("t", double: 0, digits: 12)
        e.attr("val", double: 1, digits: 12)
        e.end("controlpoint")
        e.start("controlpoint")
        e.attr("t", double: 5, digits: 12)
        e.attr("val", double: 1.5, digits: 12)
        e.end("controlpoint")
        e.end("envelope")
        e.end("timetrack")
        e.end("project")
        try w.document(e)
        let zeros = [Float](repeating: 0, count: 500)
        return Expected(stereo: [l1 + zeros + l2, r1 + zeros + r2], mono: m16 + m24)
    }

    @Test func aup3FixtureImports() throws {
        let dir = try Fixture.directory()
        let url = dir.appending(path: "fixture.aup3")
        let expected = try Self.makeFixture(at: url)
        #expect(AudacityProjectImport.canImport(url))
        let store = try BlockStore.temporary()
        let project = try AudacityProjectImport.importAUP3(from: url, store: store)
        #expect(project.sampleRate == Self.rate)
        #expect(project.metadata.title == "Fixture Song")
        #expect(project.metadata.genre == "Podcast")
        #expect(project.metadata.custom["Custom Key"] == "Custom Value")
        #expect(project.tracks.map(\.kind) == [.audio, .audio, .label, .time])

        let stereo = project.tracks[0]
        #expect(stereo.name == "Stereo Music")
        #expect(stereo.channelCount == 2)
        #expect(abs(stereo.gainDB - 20 * log10(0.5)) < 1e-9)
        #expect(stereo.pan == -0.25)
        #expect(stereo.isSoloed && !stereo.isMuted)
        #expect(stereo.color == .green)
        #expect(stereo.clips.count == 1)
        let clip = stereo.clips[0]
        #expect(clip.name == "Clip A")
        #expect(clip.trimStart == 4410 && clip.trimEnd == 2205)
        #expect(abs(clip.start - 1.1) < 1e-9)
        #expect(abs(clip.sourceStart - 1.0) < 1e-9)
        #expect(clip.envelope.points.map(\.time) == [0.2, 0.25])
        #expect(clip.envelope.points.map(\.value) == [1.0, 0.5])
        for c in 0..<2 {
            #expect(try SequenceReader(store: store, sequence: clip.channels[c]).readAll() == expected.stereo[c])
        }

        let mono = project.tracks[1]
        #expect(mono.channelCount == 1 && mono.isMuted)
        #expect(mono.clips.first?.start == 3.5)
        let monoSamples = try SequenceReader(store: store, sequence: mono.clips[0].channels[0]).readAll()
        #expect(monoSamples == expected.mono)

        let labels = project.tracks[2].labels
        #expect(project.tracks[2].name == "Chapters")
        #expect(labels.map(\.text) == ["Point", "Région"])
        #expect(labels[0].isPoint && labels[1].end == 2)
        #expect(labels[1].lowHz == 200 && labels[1].highHz == 4000 && labels[0].lowHz == nil)

        let time = project.tracks[3].timeEnvelope
        #expect(time.points.map(\.value) == [100, 150])
        #expect(time.interpolation == .logarithmic)
        #expect(time.minValue == 50 && time.maxValue == 200)
    }

    @Test func binaryXMLRoundTripAllFieldTypes() throws {
        var e = AudacityBinaryXML.Encoder()
        e.header()
        e.start("root")
        e.attr("s", "héllo ✓")
        e.attr("i", int: -42)
        e.attr("b", bool: true)
        e.attr("l", long: 123_456)
        e.attr("ll", longLong: 1 << 40)
        e.attr("z", sizeT: 4_000_000_000)
        e.attr("f", float: 0.25)
        e.attr("d", double: -1.5e-3)
        e.start("child")
        e.end("child")
        e.end("root")
        let root = try AudacityBinaryXML.decode(dict: e.dict.data, doc: e.doc.data)
        #expect(root.name == "root")
        #expect(root.string("s") == "héllo ✓")
        #expect(root.int("i") == -42)
        #expect(root.bool("b"))
        #expect(root.int("l") == 123_456)
        #expect(root.int("ll") == 1 << 40)
        #expect(root.int("z") == 4_000_000_000)
        #expect(root.double("f") == 0.25)
        #expect(root.double("d") == -1.5e-3)
        #expect(root.children.map(\.name) == ["child"])
    }

    @Test func autosaveDocumentWinsLikeAudacityRecovery() throws {
        let dir = try Fixture.directory()
        let url = dir.appending(path: "recover.aup3")
        _ = try Self.makeFixture(at: url)
        // Add an autosave document with a different title, as after a crash.
        let w = try AUP3FixtureWriterAppender(url: url)
        var e = AudacityBinaryXML.Encoder()
        e.start("project")
        e.attr("rate", double: 48_000)
        e.start("tags")
        e.start("tag")
        e.attr("name", "TITLE")
        e.attr("value", "Recovered")
        e.end("tag")
        e.end("tags")
        e.end("project")
        try w.autosave(e)
        let project = try AudacityProjectImport.importAUP3(from: url, store: try BlockStore.temporary())
        #expect(project.metadata.title == "Recovered")
        #expect(project.sampleRate == 48_000)
    }

    @Test func nonAudacityFilesAreRejected() throws {
        let dir = try Fixture.directory()
        let url = dir.appending(path: "other.aup3")
        try Data("not sqlite".utf8).write(to: url)
        #expect(!AudacityProjectImport.canImport(url))
        #expect(throws: (any Error).self) { _ = try AudacityProjectImport.importAUP3(from: url, store: try BlockStore.temporary()) }
    }
}

/// Opens an existing fixture to add an autosave row.
final class AUP3FixtureWriterAppender {
    private var db: OpaquePointer?
    init(url: URL) throws {
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw SoniqueIOError.writeFailed("sqlite open") }
    }
    deinit { sqlite3_close(db) }

    func autosave(_ e: AudacityBinaryXML.Encoder) throws {
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "INSERT INTO autosave (id, dict, doc) VALUES (1, ?1, ?2);", -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let dict = e.dict.data, doc = e.doc.data
        _ = dict.withUnsafeBytes { sqlite3_bind_blob(stmt, 1, $0.baseAddress, Int32(dict.count), transient) }
        _ = doc.withUnsafeBytes { sqlite3_bind_blob(stmt, 2, $0.baseAddress, Int32(doc.count), transient) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw SoniqueIOError.writeFailed("autosave") }
    }
}
