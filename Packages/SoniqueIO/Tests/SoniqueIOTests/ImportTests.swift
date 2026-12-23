import AVFoundation
import Foundation
import SoniqueCore
import Testing
@testable import SoniqueIO

@Suite struct ImportTests {
    @Test func opusDemuxDecoderMatchesSource() async throws {
        let dir = try Fixture.directory()
        let n = 96_000
        let input = Fixture.chirp(from: 300, to: 5000, rate: 48_000, count: n, amplitude: 0.5)
        let url = try Fixture.export([input, input.map { $0 * 0.5 }], rate: 48_000, settings: .defaults(for: .opus), to: dir.appending(path: "d.opus"))
        let store = try BlockStore.temporary()
        let cancel = CancellationFlag()
        let factory = SinkFactory(store: store, targetRate: nil) { _ in }
        let sink = try OggOpusSource.decode(url, makeSink: factory.make(cancel))
        let channels = try sink.finish()
        let out = try channels.map { try SequenceReader(store: store, sequence: $0).readAll() }
        #expect(out.count == 2)
        #expect(out[0].count == n, "pre-skip and end trimming give the exact length")
        let r = Fixture.alignedCorrelation(input, out[0], maxLag: 1000)
        #expect(r.corr > 0.98)
        #expect(r.lag == 0, "lag \(r.lag), core audio probe: \(ExtAudioFileSource.probe(url) != nil)")
        let info = try AudioImport.probe(url)
        #expect(info.codecName == "Opus" && info.frameCount == Int64(n))
    }

    @Test func progressIsReportedWithPartialBlocks() async throws {
        let dir = try Fixture.directory()
        // 60 s of 48 kHz stereo float so several 1 M-sample blocks are flushed.
        let frames = 48_000 * 60
        let a = Fixture.sine(220, rate: 48_000, count: frames, amplitude: 0.3)
        var s = ExportSettings(format: .wav, sampleRate: 48_000, channelCount: 2)
        s.pcmFormat = .int16
        s.dither = .none
        let url = try Fixture.export([a, a], rate: 48_000, settings: s, to: dir.appending(path: "p.wav"), chunk: 480_000)
        let store = try BlockStore.temporary()
        let log = ProgressLog()
        let audio = try await AudioImport.importAudio(from: url, store: store, targetSampleRate: nil) { log.add($0) }
        let events = log.events
        #expect(events.count >= 3)
        #expect(events.last?.fraction == 1)
        #expect(events.contains { $0.fraction > 0 && $0.fraction < 1 && !($0.partialChannels.first?.blocks.isEmpty ?? true) })
        #expect(zip(events, events.dropFirst()).allSatisfy { $0.fraction <= $1.fraction })
        #expect(audio.frameCount == Int64(frames))
    }

    @Test func importCanBeCancelled() async throws {
        let dir = try Fixture.directory()
        let frames = 48_000 * 30
        let a = Fixture.sine(220, rate: 48_000, count: frames, amplitude: 0.3)
        var s = ExportSettings(format: .wav, sampleRate: 48_000, channelCount: 1)
        s.pcmFormat = .int16
        s.dither = .none
        let url = try Fixture.export([a], rate: 48_000, settings: s, to: dir.appending(path: "c.wav"), chunk: 480_000)
        let store = try BlockStore.temporary()
        let log = ProgressLog()
        let resume = DispatchSemaphore(value: 0)
        let task = Task {
            try await AudioImport.importAudio(from: url, store: store, targetSampleRate: nil) { p in
                log.add(p)
                // Hold the decoder at its first progress report until the test has cancelled.
                if log.events.count == 1 { _ = resume.wait(timeout: .now() + 5) }
            }
        }
        while log.events.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        task.cancel()
        resume.signal()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(log.events.last?.fraction ?? 1 < 1)
    }

    @Test func movieAudioTrackImportsThroughAVFoundation() async throws {
        let dir = try Fixture.directory()
        let url = dir.appending(path: "clip.mov")
        let tone = Fixture.sine(1000, rate: 48_000, count: 48_000, amplitude: 0.5)
        try await MovieFixture.write(tone, rate: 48_000, to: url)
        let info = try AudioImport.probe(url)
        #expect(info.channelCount == 1)
        #expect(abs(info.duration - 1) < 0.05)
        let store = try BlockStore.temporary()
        let (audio, out) = try await Fixture.importAll(url, store: store)
        #expect(audio.sampleRate == 48_000)
        #expect(abs(out[0].count - 48_000) <= 1024)
        #expect(Fixture.alignedCorrelation(tone, out[0], maxLag: 2048).corr > 0.98)
    }

    @Test func dualMonoImportsRepeatedlyIntoOneStore() async throws {
        let dir = try Fixture.directory()
        let mono = Fixture.noise(count: 2_500_000, seed: 21, amplitude: 0.5)
        var s = ExportSettings(format: .wav, sampleRate: 48_000, channelCount: 2)
        s.pcmFormat = .float32
        let url = try Fixture.export([mono, mono], rate: 48_000, settings: s, to: dir.appending(path: "dual.wav"), chunk: 250_000)
        let store = try BlockStore.temporary()
        for _ in 0..<3 {
            let audio = try await AudioImport.importAudio(from: url, store: store, targetSampleRate: nil) { _ in }
            #expect(audio.channels[0] == audio.channels[1], "identical channels share blocks")
        }
        #expect(store.workingBlockIDs().count == 3)
    }

    @Test func probeRejectsGarbage() throws {
        let dir = try Fixture.directory()
        let url = dir.appending(path: "junk.bin")
        try Data((0..<4096).map { UInt8($0 & 0xFF) }).write(to: url)
        #expect(throws: SoniqueIOError.self) { try AudioImport.probe(url) }
        #expect(AudioImport.supportedFileExtensions.contains("flac"))
        #expect(AudioImport.supportedContentTypes.contains(.wav))
    }
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ImportProgress] = []
    func add(_ p: ImportProgress) { lock.withLock { stored.append(p) } }
    var events: [ImportProgress] { lock.withLock { stored } }
}

/// Writes an audio-only QuickTime movie with AVAssetWriter (AAC track).
enum MovieFixture {
    static func write(_ samples: [Float], rate: Double, to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        var asbd = AudioStreamBasicDescription.interleavedPCM(sampleRate: rate, channels: 1, bits: 32, float: true)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        var pos = 0
        while pos < samples.count {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            let n = min(4096, samples.count - pos)
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n * 4, blockAllocator: nil, customBlockSource: nil,
                                               offsetToData: 0, dataLength: n * 4, flags: 0, blockBufferOut: &block)
            guard let block, let format else { throw SoniqueIOError.writeFailed("fixture") }
            samples[pos..<(pos + n)].withUnsafeBytes { raw in
                if let base = raw.baseAddress { CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: n * 4) }
            }
            var buffer: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: n,
                                                                 presentationTimeStamp: CMTime(value: CMTimeValue(pos), timescale: CMTimeScale(rate)),
                                                                 packetDescriptions: nil, sampleBufferOut: &buffer)
            if let buffer { input.append(buffer) }
            pos += n
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? SoniqueIOError.writeFailed("fixture movie") }
    }
}
