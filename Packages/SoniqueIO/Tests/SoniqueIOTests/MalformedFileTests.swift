import AVFoundation
import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueIO

/// Audio files come from anywhere. Whatever their headers claim, opening one may fail but must not crash,
/// hang or fill the memory.
@Suite struct MalformedFileTests {
    private func file(_ data: Data, _ ext: String) throws -> URL {
        let url = try Fixture.directory().appending(path: "bad.\(ext)")
        try data.write(to: url)
        return url
    }

    private func atom(_ type: String, _ body: Data) -> Data {
        var w = ByteWriter()
        w.u32be(UInt32(8 + body.count)); w.fourCC(type); w.bytes(body)
        return w.data
    }

    // MARK: Lengths that overflow

    @Test func rf64DataSizeNearTheIntegerLimit() throws {
        var w = ByteWriter()
        w.fourCC("RF64"); w.u32le(0xFFFF_FFFF); w.fourCC("WAVE")
        w.fourCC("ds64"); w.u32le(28); w.u64le(0); w.u64le(.max); w.u64le(0); w.u32le(0)
        w.fourCC("data"); w.u32le(0xFFFF_FFFF); w.zeros(64)
        #expect(RIFFMetadata.chunks(try file(w.data, "wav")).map(\.id) == ["ds64", "data"])
    }

    @Test func mp4AtomSizesNearTheIntegerLimit() throws {
        var w = ByteWriter()
        w.u32be(16); w.fourCC("ftyp"); w.fourCC("M4A "); w.u32be(0)
        w.u32be(1); w.fourCC("mdat"); w.u64be(.max)
        #expect(MP4File.topLevel(try file(w.data, "m4a")).count == 2)
        var inner = ByteWriter()
        inner.u32be(1); inner.fourCC("trak"); inner.u64be(.max)
        #expect(MP4Atom.parse(inner.data).isEmpty)
    }

    @Test func mp4NestedThousandsDeep() {
        let levels = 20_000
        var w = ByteWriter()
        for i in 0..<levels { w.u32be(UInt32((levels - i) * 8)); w.fourCC("moov") }
        #expect(MP4Atom.parse(w.data).count == 1)
    }

    @Test func mp4SampleTablesClaimingBillionsOfEntries() {
        var stsz = ByteWriter(), stsc = ByteWriter(), co64 = ByteWriter()
        stsz.u32be(0); stsz.u32be(4); stsz.u32be(1_000)
        stsc.u32be(0); stsc.u32be(.max); stsc.u32be(1); stsc.u32be(.max); stsc.u32be(1)
        co64.u32be(0); co64.u32be(2); co64.u64be(.max - 1); co64.u64be(0)
        let stbl = MP4Atom("stbl", children: [MP4Atom("stsz", payload: stsz.data), MP4Atom("stsc", payload: stsc.data), MP4Atom("co64", payload: co64.data)])
        #expect(MP4SampleTable.sampleLocations(stbl).count == 1_000)
    }

    @Test func mp4DurationTooLongForAnInteger() throws {
        var mdhd = ByteWriter(), stsd = ByteWriter(), hdlr = ByteWriter()
        mdhd.u8(1); mdhd.zeros(3); mdhd.zeros(16); mdhd.u32be(1); mdhd.u64be(.max)
        hdlr.zeros(8); hdlr.fourCC("soun")
        stsd.zeros(8); stsd.u32be(36); stsd.fourCC("mp4a"); stsd.zeros(16); stsd.u16be(2); stsd.u16be(16); stsd.zeros(4); stsd.u32be(48_000 << 16)
        let mdia = atom("mdhd", mdhd.data) + atom("hdlr", hdlr.data) + atom("minf", atom("stbl", atom("stsd", stsd.data)))
        let url = try file(atom("ftyp", Data("qt  ".utf8)) + atom("moov", atom("trak", atom("mdia", mdia))), "mov")
        #expect(try #require(MP4Reader.probe(url)).frameCount == 1_000_000_000_000_000)
    }

    // MARK: Audacity projects

    private func decode(_ build: (inout ByteWriter) -> Void) throws -> AudacityElement {
        var dict = ByteWriter(), doc = ByteWriter()
        dict.u8(0); dict.u8(1); dict.u8(15); dict.u16le(1); dict.u16le(1); dict.bytes(Data("a".utf8))
        build(&doc)
        return try AudacityBinaryXML.decode(dict: dict.data, doc: doc.data)
    }

    @Test func audacityNegativeLengthDoesNotLoop() {
        #expect(throws: AudacityBinaryXML.DecodeError.self) { try decode { $0.u8(12); $0.i32le(-5) } }
        #expect(throws: AudacityBinaryXML.DecodeError.self) { try decode { $0.u8(12); $0.i32le(-1_000_000) } }
    }

    @Test func audacityNestedThousandsDeep() {
        #expect(throws: AudacityBinaryXML.DecodeError.tooDeep) { try decode { for _ in 0..<200_000 { $0.u8(1); $0.u16le(1) } } }
    }

    @Test func audacityNumbersThatDoNotFit() {
        #expect(AudacityValue.double(1e300).int == nil)
        #expect(AudacityValue.double(.nan).double == nil)
        #expect(AudacityValue.string("inf").double == nil)
        #expect(AudacityValue.double(3.9).int == 3)
    }

    // MARK: Text formats

    /// A project holding NaN or infinity can't be saved (JSON has neither), so they must not get in.
    @Test func labelsWithNaNOrInfinityAreSkipped() {
        #expect(LabelFile.parse("nan\tinf\tA\n1.5\t2\tB\ninf\tC\n1e300\t1e300\tD\n").map(\.text) == ["B"])
        #expect(throws: SampleDataImport.ParseError.self) { try SampleDataImport.parse("0.5\nnan\n") }
    }

    // MARK: Samples

    private func floatWAV(_ samples: [Float], rate: UInt32 = 48_000, channels: UInt16 = 1) -> Data {
        var w = ByteWriter()
        w.fourCC("RIFF"); w.u32le(UInt32(36 + samples.count * 4)); w.fourCC("WAVE")
        w.fourCC("fmt "); w.u32le(16); w.u16le(3); w.u16le(channels); w.u32le(rate)
        w.u32le(rate &* 4 &* UInt32(channels)); w.u16le(4 &* channels); w.u16le(32)
        w.fourCC("data"); w.u32le(UInt32(samples.count * 4))
        for s in samples { w.f32le(s) }
        return w.data
    }

    @Test func nanAndInfinityBecomeSilence() async throws {
        var samples = Fixture.sine(440, rate: 48_000, count: 200_000)
        for i in [0, 777, 150_000] { samples[i] = i == 777 ? .infinity : .nan }
        let store = try BlockStore.temporary()
        let (_, out) = try await Fixture.importAll(try file(floatWAV(samples), "wav"), store: store)
        for i in [0, 777, 150_000] { samples[i] = 0 }
        #expect(out[0] == samples)
    }

    @Test func oneHertzFileIsRefusedInsteadOfGrowing48000Times() async throws {
        let url = try file(floatWAV([Float](repeating: 0.5, count: 100_000), rate: 1), "wav")
        let store = try BlockStore.temporary()
        await #expect(throws: (any Error).self) { try await AudioImport.importAudio(from: url, store: store, targetSampleRate: 48_000) { _ in } }
    }

    // MARK: Movies with more than two channels

    /// Cameras and recorders write 4- and 6-channel movies.
    @Test(arguments: [4, 6]) func multichannelMovieImports(channels: Int) async throws {
        let url = try Fixture.directory().appending(path: "multi.mov")
        let layout = try #require(AVAudioChannelLayout(layoutTag: channels == 4 ? kAudioChannelLayoutTag_Quadraphonic : kAudioChannelLayoutTag_MPEG_5_1_A))
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: true, channelLayout: layout)
        let caf = url.deletingPathExtension().appendingPathExtension("caf")
        do {
            let f = try AVAudioFile(forWriting: caf, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: true)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000))
            buffer.frameLength = 24_000
            let p = try #require(buffer.floatChannelData)[0]
            for i in 0..<24_000 { for c in 0..<channels { p[i * channels + c] = Float(c + 1) * 0.1 } }
            try f.write(from: buffer)
        }
        let session = try #require(AVAssetExportSession(asset: AVURLAsset(url: caf), presetName: AVAssetExportPresetPassthrough))
        try await session.export(to: url, as: .mov)
        let store = try BlockStore.temporary()
        let (audio, out) = try await Fixture.importAll(url, store: store)
        #expect(audio.channels.count == channels)
        for c in 0..<min(channels, out.count) { #expect(abs(out[c][12_000] - Float(c + 1) * 0.1) < 1e-4) }
    }

    // MARK: Fuzzing

    /// Damages real files of every kind the importer parses itself, and opens each one fully.
    @Test(arguments: [ExportFormat.ogg, .opus, .wav, .aiff, .flac, .mp3, .aac])
    func damagedFilesNeverCrash(format: ExportFormat) async throws {
        let dir = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let audio = [Fixture.sine(440, rate: 48_000, count: 24_000), Fixture.noise(count: 24_000, seed: 5, amplitude: 0.3)]
        var settings = ExportSettings.defaults(for: format)
        settings.sampleRate = 48_000
        settings.channelCount = 2
        let good = dir.appending(path: "good.\(format.fileExtension)")
        try Fixture.export(audio, rate: 48_000, settings: settings, to: good, metadata: Fixture.metadata,
                           chapters: [ChapterMark(start: 0, end: 0.2, title: "A"), ChapterMark(start: 0.2, end: 0.5, title: "B")])
        let bytes = [UInt8](try Data(contentsOf: good))
        var r = FastRandom(seed: 0xF00D)
        let rounds = Int(ProcessInfo.processInfo.environment["SONIQUE_FUZZ_ROUNDS"] ?? "") ?? 60
        for i in 0..<rounds {
            var b = bytes
            // Headers get most of the damage; every third file is also cut short.
            for _ in 0..<(1 + Int(r.next() % 12)) {
                let span = r.next() % 4 == 0 ? b.count : min(b.count, 2_048)
                let at = Int(r.next() % UInt64(span))
                b[at] = [0, 0xFF, 0x7F, 0x80, UInt8(truncatingIfNeeded: r.next())][Int(r.next() % 5)]
            }
            if i % 3 == 0 { b.removeLast(Int(r.next() % UInt64(b.count))) }
            if format == .ogg || format == .opus { OggFixer.repair(&b) }
            let url = dir.appending(path: "bad-\(i).\(format.fileExtension)")
            try Data(b).write(to: url)
            let store = try BlockStore.temporary()
            _ = MetadataIO.readAll(url)
            _ = try? await AudioImport.importAudio(from: url, store: store, targetSampleRate: nil) { _ in }
            try? FileManager.default.removeItem(at: store.workingDirectory)
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// Recomputes Ogg page checksums, so damaged packets reach the decoder instead of being dropped by libogg.
enum OggFixer {
    private static let table: [UInt32] = (0..<256).map { i in
        var r = UInt32(i) << 24
        for _ in 0..<8 { r = r & 0x8000_0000 != 0 ? (r << 1) ^ 0x04C1_1DB7 : r << 1 }
        return r
    }

    static func repair(_ b: inout [UInt8]) {
        var i = 0
        while i + 27 <= b.count {
            guard b[i] == 0x4F, b[i + 1] == 0x67, b[i + 2] == 0x67, b[i + 3] == 0x53 else { i += 1; continue }
            let segments = Int(b[i + 26])
            guard i + 27 + segments <= b.count else { return }
            let body = b[(i + 27)..<(i + 27 + segments)].reduce(0) { $0 + Int($1) }
            let end = i + 27 + segments + body
            guard end <= b.count else { return }
            for k in 22..<26 { b[i + k] = 0 }
            var crc: UInt32 = 0
            for k in i..<end { crc = (crc << 8) ^ table[Int((crc >> 24) ^ UInt32(b[k]))] }
            for k in 0..<4 { b[i + 22 + k] = UInt8(truncatingIfNeeded: crc >> UInt32(8 * k)) }
            i = end
        }
    }
}
