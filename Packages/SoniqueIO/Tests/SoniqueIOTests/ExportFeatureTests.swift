import AudioToolbox
import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueIO

@Suite struct ExportFeatureTests {
    @Test func rf64HeaderSwitchesAbove4GB() {
        let small = WAVLayout.header(channels: 2, sampleRate: 48_000, bits: 24, isFloat: false, dataSize: 1000)
        let big = WAVLayout.header(channels: 2, sampleRate: 48_000, bits: 24, isFloat: false, dataSize: 5_000_000_000, trailingSize: 100)
        #expect(small.count == big.count, "header length must not change so the data offset stays fixed")
        #expect(small.prefix(4) == Data("RIFF".utf8))
        #expect(small.subdata(in: 12..<16) == Data("JUNK".utf8))
        #expect(big.prefix(4) == Data("RF64".utf8))
        var r = ByteReader(big, offset: 4)
        #expect(r.u32le() == 0xFFFF_FFFF)
        #expect(r.fourCC() == "WAVE")
        #expect(r.fourCC() == "ds64")
        #expect(r.u32le() == 28)
        let riffSize = r.u64le()
        #expect(riffSize == UInt64(big.count) - 8 + 5_000_000_000 + 100)
        #expect(r.u64le() == 5_000_000_000)
        #expect(r.u64le() == 5_000_000_000 / 6)
        // data chunk size placeholder
        #expect(big.suffix(8).prefix(4) == Data("data".utf8))
        var tail = ByteReader(big.suffix(4))
        #expect(tail.u32le() == 0xFFFF_FFFF)
        // Boundary: exactly at the limit stays RIFF, one byte more becomes RF64.
        let mono8 = WAVLayout.header(channels: 1, sampleRate: 8000, bits: 8, isFloat: false, dataSize: 0)
        let headerOverhead = UInt64(mono8.count) - 8
        let limit = (UInt64(UInt32.max) - headerOverhead) & ~1
        #expect(WAVLayout.header(channels: 1, sampleRate: 8000, bits: 8, isFloat: false, dataSize: limit).prefix(4) == Data("RIFF".utf8))
        #expect(WAVLayout.header(channels: 1, sampleRate: 8000, bits: 8, isFloat: false, dataSize: limit + 2).prefix(4) == Data("RF64".utf8))
    }

    @Test func forcedRF64FileIsReadableByCoreAudio() async throws {
        let dir = try Fixture.directory()
        let url = dir.appending(path: "rf64.wav")
        let tone = Fixture.sine(1000, rate: 48_000, count: 4800)
        let encoder = try PCMContainerEncoder(url: url, container: .wav, channels: 1, sampleRate: 48_000, format: .int16, dither: .none,
                                              metadata: ProjectMetadata(), chapters: [])
        encoder.forceRF64 = true
        try tone.withUnsafeBufferPointer { try encoder.encode([$0.base], frames: tone.count) }
        try encoder.finish()
        #expect(FormatSniffer.sniff(url) == .rf64)
        let store = try BlockStore.temporary()
        let (_, out) = try await Fixture.importAll(url, store: store)
        #expect(out[0] == Fixture.quantized(tone, bits: 16))
    }

    @Test func exportResamples44100To48000KeepingPitch() async throws {
        let dir = try Fixture.directory()
        let tone = Fixture.sine(1000, rate: 44_100, count: 44_100)
        var s = ExportSettings(format: .wav, sampleRate: 48_000, channelCount: 1)
        s.pcmFormat = .float32
        let url = try Fixture.export([tone], rate: 44_100, settings: s, to: dir.appending(path: "sr.wav"))
        let info = try AudioImport.probe(url)
        #expect(info.sampleRate == 48_000)
        #expect(abs(Double(info.frameCount) - 48_000) <= 2)
        let store = try BlockStore.temporary()
        let (_, out) = try await Fixture.importAll(url, store: store)
        let f = Fixture.dominantFrequency(Array(out[0][4000..<(4000 + 16_384)]), rate: 48_000)
        #expect(abs(f - 1000) < 0.5, "measured \(f) Hz")
        // Output level is preserved (no gain change from SRC).
        let rms = VectorOps.rms(Array(out[0][4000..<40_000]), 36_000)
        #expect(abs(rms - 0.5 / Float(2).squareRoot()) < 0.005)
    }

    @Test func importResamplesToTargetRate() async throws {
        let dir = try Fixture.directory()
        let tone = Fixture.sine(1000, rate: 48_000, count: 48_000)
        var s = ExportSettings(format: .wav, sampleRate: 48_000, channelCount: 1)
        s.pcmFormat = .float32
        let url = try Fixture.export([tone], rate: 48_000, settings: s, to: dir.appending(path: "in.wav"))
        let store = try BlockStore.temporary()
        let (audio, out) = try await Fixture.importAll(url, store: store, rate: 44_100)
        #expect(audio.sampleRate == 44_100)
        #expect(abs(out[0].count - 44_100) <= 2)
        let f = Fixture.dominantFrequency(Array(out[0][4000..<(4000 + 16_384)]), rate: 44_100)
        #expect(abs(f - 1000) < 0.5)
    }

    @Test func tpdfDitherNoiseStatistics() {
        let n = 200_000
        let silence = [Float](repeating: 0, count: n)
        var out = [Int32](repeating: 0, count: n)
        var q = Quantizer(bits: 16, dither: .triangle, channels: 1, sampleRate: 48_000)
        silence.withUnsafeBufferPointer { src in out.withUnsafeMutableBufferPointer { q.quantize(src.base, channel: 0, count: n, into: $0.base, step: 1) } }
        // TPDF in ±1 LSB on silence: P(|d| > 0.5) = 1/4 → output ∈ {-1, 0, 1}, RMS = 0.5 LSB.
        #expect(out.allSatisfy { abs($0) <= 1 })
        let rms = (out.reduce(0.0) { $0 + Double($1 * $1) } / Double(n)).squareRoot()
        #expect(abs(rms - 0.5) < 0.01, "TPDF RMS \(rms)")
        let mean = out.reduce(0.0) { $0 + Double($1) } / Double(n)
        #expect(abs(mean) < 0.01)

        var rect = Quantizer(bits: 16, dither: .rectangle, channels: 1, sampleRate: 48_000)
        // Rectangular dither on a DC of 0.25 LSB: output is 0 or 1, mean equals the DC (dither linearizes).
        let dc = [Float](repeating: Float(0.25 / 32768), count: n)
        dc.withUnsafeBufferPointer { src in out.withUnsafeMutableBufferPointer { rect.quantize(src.base, channel: 0, count: n, into: $0.base, step: 1) } }
        let dcMean = out.reduce(0.0) { $0 + Double($1) } / Double(n)
        #expect(abs(dcMean - 0.25) < 0.01)

        var none = Quantizer(bits: 16, dither: .none, channels: 1, sampleRate: 48_000)
        dc.withUnsafeBufferPointer { src in out.withUnsafeMutableBufferPointer { none.quantize(src.base, channel: 0, count: n, into: $0.base, step: 1) } }
        #expect(out.allSatisfy { $0 == 0 })
    }

    @Test func shapedDitherTiltsNoiseTowardsHighFrequencies() {
        let n = 1 << 16
        let input = Fixture.sine(997, rate: 44_100, count: n, amplitude: Float(100.3 / 32768))
        func noiseSpectrum(_ type: DitherType) -> (low: Double, high: Double) {
            var out = [Int32](repeating: 0, count: n)
            var q = Quantizer(bits: 16, dither: type, channels: 1, sampleRate: 44_100)
            input.withUnsafeBufferPointer { src in out.withUnsafeMutableBufferPointer { q.quantize(src.base, channel: 0, count: n, into: $0.base, step: 1) } }
            let error = (0..<n).map { Float(Double(out[$0]) - Double(input[$0]) * 32768) }
            let size = 4096
            let fft = RealFFT(size: size)
            var power = [Double](repeating: 0, count: size / 2 + 1)
            var p = [Float](repeating: 0, count: size / 2 + 1)
            for frame in stride(from: 0, to: n - size, by: size) {
                fft.powerSpectrum(Array(error[frame..<(frame + size)]), into: &p)
                for k in 0..<p.count { power[k] += Double(p[k]) }
            }
            let low = power[10..<280].reduce(0, +) / 270   // ~100 Hz – 3 kHz
            let high = power[1580..<2000].reduce(0, +) / 420 // ~17 – 21.5 kHz
            return (low, high)
        }
        let flat = noiseSpectrum(.triangle)
        let shaped = noiseSpectrum(.shaped)
        let flatTilt = 10 * log10(flat.high / flat.low)
        let shapedTilt = 10 * log10(shaped.high / shaped.low)
        #expect(abs(flatTilt) < 1.5, "TPDF should be white, tilt \(flatTilt) dB")
        #expect(shapedTilt > 20, "shaped tilt \(shapedTilt) dB")
        #expect(10 * log10(shaped.low / flat.low) < -3, "shaping lowers the audible-band noise")
    }

    @Test func flacCompressionLevelChangesSizeNotSamples() async throws {
        let dir = try Fixture.directory()
        let n = 96_000
        let signal = zip(Fixture.chirp(from: 100, to: 8000, rate: 48_000, count: n, amplitude: 0.5), Fixture.noise(count: n, seed: 3, amplitude: 0.01)).map(+)
        var sizes: [Int] = []
        let store = try BlockStore.temporary()
        for level in [0, 8] {
            var s = ExportSettings.defaults(for: .flac)
            s.flacLevel = level
            s.flacBitDepth = 16
            s.dither = .none
            let url = try Fixture.export([signal], rate: 48_000, settings: s, to: dir.appending(path: "level\(level).flac"))
            sizes.append((try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
            let (_, out) = try await Fixture.importAll(url, store: store)
            #expect(out[0] == Fixture.quantized(signal, bits: 16))
        }
        #expect(sizes[0] > sizes[1] + sizes[1] / 10, "level 0 \(sizes[0]) bytes vs level 8 \(sizes[1]) bytes")
    }

    @Test func formatAvailabilityAndDefaults() {
        #expect(ExportFormat.wav.isAvailable && ExportFormat.mp3.isAvailable && ExportFormat.ogg.isAvailable)
        #expect(ExportFormat.amr.isAvailable == CodecAvailability.canEncode(kAudioFormatAMR))
        #expect(ExportSettings.defaults(for: .amr).sampleRate == 8000)
        #expect(ExportFormat.alac.fileExtension == "m4a")
        #expect(AudioFileWriter.outputRate(ExportSettings(format: .opus, sampleRate: 44_100)) == 48_000)
    }

    @Test func amrExportWhenEncoderExists() async throws {
        guard ExportFormat.amr.isAvailable else {
            #expect(throws: SoniqueIOError.self) {
                _ = try AudioFileWriter(url: FileManager.default.temporaryDirectory.appending(path: "x.amr"), settings: .defaults(for: .amr),
                                        inputSampleRate: 8000, inputChannelCount: 1, metadata: ProjectMetadata(), chapters: [])
            }
            return
        }
        let dir = try Fixture.directory()
        let url = try Fixture.export([Fixture.sine(400, rate: 8000, count: 8000)], rate: 8000, settings: .defaults(for: .amr), to: dir.appending(path: "a.amr"))
        #expect(try AudioImport.probe(url).codecName == "AMR")
    }

    @Test func cancelRemovesPartialFile() throws {
        let dir = try Fixture.directory()
        for format in [ExportFormat.wav, .flac, .mp3, .ogg, .aac] where format.isAvailable {
            let url = dir.appending(path: "cancel.\(format.fileExtension)")
            let writer = try AudioFileWriter(url: url, settings: .defaults(for: format), inputSampleRate: 48_000, inputChannelCount: 1,
                                             metadata: ProjectMetadata(), chapters: [])
            let tone = Fixture.sine(440, rate: 48_000, count: 4800)
            try tone.withUnsafeBufferPointer { try writer.write([$0], frameCount: tone.count) }
            writer.cancel()
            #expect(!FileManager.default.fileExists(atPath: url.path), "\(format)")
        }
    }

    @Test func replacingAnExportPreservesThePreviousFileUntilFinish() throws {
        let dir = try Fixture.directory()
        for format in [ExportFormat.wav, .flac, .mp3, .ogg, .aac] where format.isAvailable {
            let url = dir.appending(path: "existing.\(format.fileExtension)")
            let previous = Data("Previous completed export".utf8)
            try previous.write(to: url)
            let tone = Fixture.sine(440, rate: 48_000, count: 4800)
            do {
                let cancelled = try AudioFileWriter(url: url, settings: .defaults(for: format), inputSampleRate: 48_000, inputChannelCount: 1,
                                                    metadata: ProjectMetadata(), chapters: [])
                try tone.withUnsafeBufferPointer { try cancelled.write([$0], frameCount: tone.count) }
                #expect(try Data(contentsOf: url) == previous)
                cancelled.cancel()
                #expect(try Data(contentsOf: url) == previous)
            }
            let completed = try AudioFileWriter(url: url, settings: .defaults(for: format), inputSampleRate: 48_000, inputChannelCount: 1,
                                                metadata: ProjectMetadata(), chapters: [])
            try tone.withUnsafeBufferPointer { try completed.write([$0], frameCount: tone.count) }
            try completed.finish()
            #expect(try AudioImport.probe(url).duration > 0.09)
        }
    }

    @Test func bundledLibrariesExposeLicenses() {
        let libs = BundledLibraries.all
        #expect(libs.map(\.name).contains { $0.hasPrefix("LAME") })
        #expect(libs.first { $0.name.hasPrefix("LAME") }?.version == "3.100")
        #expect(libs.first { $0.name == "libvorbis" }?.version == "1.3.7")
        #expect(libs.allSatisfy { $0.license.count > 500 })
        #expect(libs.first { $0.name.hasPrefix("LAME") }?.license.contains("GNU LIBRARY GENERAL PUBLIC LICENSE") == true)
    }
}
