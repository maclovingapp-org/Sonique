import Foundation
import SoniqueCore
import Testing
@testable import SoniqueIO

@Suite struct CodecRoundTripTests {
    struct LosslessCase: CustomStringConvertible, Sendable {
        var format: ExportFormat
        var pcm: ExportSettings.PCMFormat
        var bits: Int?
        var description: String { "\(format.rawValue)-\(pcm.rawValue)-\(bits.map(String.init) ?? "")" }
    }

    static let losslessCases: [LosslessCase] = [
        LosslessCase(format: .wav, pcm: .int16),
        LosslessCase(format: .wav, pcm: .int24),
        LosslessCase(format: .wav, pcm: .int32),
        LosslessCase(format: .wav, pcm: .float32),
        LosslessCase(format: .aiff, pcm: .int16),
        LosslessCase(format: .aiff, pcm: .int24),
        LosslessCase(format: .aiff, pcm: .float32),
        LosslessCase(format: .caf, pcm: .int16),
        LosslessCase(format: .caf, pcm: .int24),
        LosslessCase(format: .caf, pcm: .float32),
        LosslessCase(format: .flac, pcm: .int16, bits: 16),
        LosslessCase(format: .flac, pcm: .int16, bits: 24),
        LosslessCase(format: .alac, pcm: .int16, bits: 16),
        LosslessCase(format: .alac, pcm: .int16, bits: 24),
    ]

    @Test(arguments: losslessCases)
    func losslessRoundTripIsBitExact(_ c: LosslessCase) async throws {
        let dir = try Fixture.directory()
        let store = try BlockStore.temporary()
        let rate = 44_100.0
        let input = [Fixture.noise(count: 30_000, seed: 1), Fixture.noise(count: 30_000, seed: 2, amplitude: 0.5)]
        var s = ExportSettings(format: c.format, sampleRate: rate, channelCount: 2)
        s.pcmFormat = c.pcm
        s.dither = .none
        if let b = c.bits {
            s.flacBitDepth = b
            s.alacBitDepth = b
        }
        let url = try Fixture.export(input, rate: rate, settings: s, to: dir.appending(path: "t.\(c.format.fileExtension)"))
        let (audio, output) = try await Fixture.importAll(url, store: store)
        #expect(audio.sampleRate == rate)
        #expect(output.count == 2)
        let bits = s.integerBitDepth
        for ch in 0..<2 {
            #expect(output[ch].count == input[ch].count)
            let expected = bits.map { Fixture.quantized(input[ch], bits: $0) } ?? input[ch]
            let mismatches = zip(expected, output[ch]).filter { $0 != $1 }.count
            #expect(mismatches == 0, "\(c): \(mismatches) samples differ in channel \(ch)")
        }
        let info = try AudioImport.probe(url)
        #expect(info.isLossless)
        #expect(info.frameCount == Int64(input[0].count))
    }

    struct LossyCase: CustomStringConvertible, Sendable {
        var format: ExportFormat
        var rate: Double
        var frameTolerance: Int
        var configure: @Sendable (inout ExportSettings) -> Void = { _ in }
        var description: String { "\(format.rawValue)@\(Int(rate))" }
    }

    static let lossyCases: [LossyCase] = [
        LossyCase(format: .aac, rate: 48_000, frameTolerance: 1024),
        LossyCase(format: .aac, rate: 44_100, frameTolerance: 1024) { $0.aacMode = .cbr; $0.aacBitrate = 192 },
        LossyCase(format: .mp3, rate: 44_100, frameTolerance: 1152),
        LossyCase(format: .mp3, rate: 44_100, frameTolerance: 1152) { $0.mp3Mode = .cbr; $0.mp3Bitrate = 192 },
        LossyCase(format: .mp3, rate: 48_000, frameTolerance: 1152) { $0.mp3Mode = .abr; $0.mp3Bitrate = 160 },
        LossyCase(format: .opus, rate: 48_000, frameTolerance: 960),
        LossyCase(format: .opus, rate: 48_000, frameTolerance: 960) { $0.opusVBR = false; $0.opusBitrate = 96; $0.opusApplication = .lowdelay },
        LossyCase(format: .ogg, rate: 48_000, frameTolerance: 64),
    ]

    @Test(arguments: lossyCases)
    func lossyRoundTripWithinTolerance(_ c: LossyCase) async throws {
        guard c.format.isAvailable else { return }
        let dir = try Fixture.directory()
        let store = try BlockStore.temporary()
        let n = Int(c.rate * 2)
        // Non-periodic signals (chirps) so alignment has a unique answer.
        let left = Fixture.chirp(from: 200, to: 4000, rate: c.rate, count: n, amplitude: 0.5)
        let right = Fixture.chirp(from: 3000, to: 300, rate: c.rate, count: n, amplitude: 0.4)
        var s = ExportSettings.defaults(for: c.format)
        s.sampleRate = c.rate
        c.configure(&s)
        let url = try Fixture.export([left, right], rate: c.rate, settings: s, to: dir.appending(path: "t.\(c.format.fileExtension)"))
        let (audio, output) = try await Fixture.importAll(url, store: store)
        #expect(audio.sampleRate == c.rate)
        #expect(output.count == 2)
        let length = output.first?.count ?? 0
        #expect(abs(length - n) <= c.frameTolerance, "\(c): \(length) frames vs \(n)")
        for (ch, original) in [left, right].enumerated() {
            let r = Fixture.alignedCorrelation(original, output[ch], maxLag: 3000)
            #expect(r.corr > 0.98, "\(c) channel \(ch): correlation \(r.corr) at lag \(r.lag)")
            #expect(abs(r.lag) <= c.frameTolerance, "\(c): lag \(r.lag)")
        }
        let info = try AudioImport.probe(url)
        #expect(!info.isLossless)
        #expect(abs(info.duration - 2) < 0.1)
    }

    @Test func monoUpmixAndStereoDownmix() async throws {
        let dir = try Fixture.directory()
        let store = try BlockStore.temporary()
        let tone = Fixture.sine(500, rate: 48_000, count: 4800)
        var s = ExportSettings(format: .wav, sampleRate: 48_000, channelCount: 2)
        s.pcmFormat = .float32
        let up = try Fixture.export([tone], rate: 48_000, settings: s, to: dir.appending(path: "up.wav"))
        let (_, upOut) = try await Fixture.importAll(up, store: store)
        #expect(upOut.count == 2)
        #expect(upOut[0] == tone && upOut[1] == tone)
        s.channelCount = 1
        let down = try Fixture.export([tone, tone.map { -$0 * 0.5 }], rate: 48_000, settings: s, to: dir.appending(path: "down.wav"))
        let (_, downOut) = try await Fixture.importAll(down, store: store)
        #expect(downOut.count == 1)
        for i in stride(from: 0, to: tone.count, by: 97) { #expect(abs(downOut[0][i] - tone[i] * 0.25) < 1e-6) }
        // Custom mapping: swap channels.
        s.channelCount = 2
        s.channelMapping = [[0, 1], [1, 0]]
        let other = tone.map { $0 * 0.1 }
        let swapped = try Fixture.export([tone, other], rate: 48_000, settings: s, to: dir.appending(path: "swap.wav"))
        let (_, swapOut) = try await Fixture.importAll(swapped, store: store)
        #expect(swapOut[0] == other && swapOut[1] == tone)
    }

    @Test func multichannelWAVKeepsEightChannels() async throws {
        let dir = try Fixture.directory()
        let store = try BlockStore.temporary()
        let channels = (0..<8).map { Fixture.sine(Double(200 * ($0 + 1)), rate: 48_000, count: 2000, amplitude: 0.1 * Float($0 + 1)) }
        var s = ExportSettings(format: .wav, sampleRate: 48_000, channelCount: 8)
        s.pcmFormat = .float32
        let url = try Fixture.export(channels, rate: 48_000, settings: s, to: dir.appending(path: "8ch.wav"))
        let (audio, out) = try await Fixture.importAll(url, store: store)
        #expect(audio.channels.count == 8)
        #expect(out == channels)
    }
}
