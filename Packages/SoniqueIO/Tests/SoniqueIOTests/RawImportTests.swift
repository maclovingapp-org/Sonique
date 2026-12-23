import Foundation
import SoniqueCore
import Testing
@testable import SoniqueIO

@Suite struct RawImportTests {
    /// Encodes planar test audio with `encoding` (the inverse of the raw decoder).
    static func encode(_ channels: [[Float]], _ encoding: RawImportSettings.Encoding, big: Bool) -> Data {
        var out = Data()
        let frames = channels[0].count
        var vox = [RawCodecs.VoxState](repeating: RawCodecs.VoxState(), count: channels.count)
        var nibbles: [UInt8] = []
        func put(_ v: UInt64, _ bytes: Int) {
            for k in 0..<bytes { out.append(UInt8((v >> UInt64(big ? 8 * (bytes - 1 - k) : 8 * k)) & 0xFF)) }
        }
        for f in 0..<frames {
            for c in 0..<channels.count {
                let x = Double(channels[c][f])
                switch encoding {
                case .int8: out.append(UInt8(bitPattern: Int8((x * 128).rounded())))
                case .uint8: out.append(UInt8((x * 128).rounded() + 128))
                case .int16: put(UInt64(UInt16(bitPattern: Int16((x * 32768).rounded()))), 2)
                case .int24: put(UInt64(UInt32(bitPattern: Int32((x * 8_388_608).rounded())) & 0xFFFFFF), 3)
                case .int32: put(UInt64(UInt32(bitPattern: Int32((x * 2_147_483_648).rounded()))), 4)
                case .float32: put(UInt64(Float(x).bitPattern), 4)
                case .float64: put(x.bitPattern, 8)
                case .uLaw: out.append(RawCodecs.linearToULaw(Int16((x * 32767).rounded())))
                case .aLaw: out.append(RawCodecs.linearToALaw(Int16((x * 32767).rounded())))
                case .voxADPCM: nibbles.append(vox[c].encode(Int((x * 2047).rounded())))
                }
            }
        }
        if encoding == .voxADPCM {
            for i in stride(from: 0, to: nibbles.count, by: 2) {
                out.append(nibbles[i] << 4 | (i + 1 < nibbles.count ? nibbles[i + 1] : 0))
            }
        }
        return out
    }

    static let cases: [(RawImportSettings.Encoding, RawImportSettings.ByteOrder, Double)] = [
        (.int8, .little, 1.0 / 128), (.uint8, .little, 1.0 / 128), (.int16, .little, 1.0 / 32768), (.int16, .big, 1.0 / 32768),
        (.int24, .little, 1e-9), (.int24, .big, 1e-9), (.int32, .little, 1e-7), (.int32, .big, 1e-7),
        (.float32, .little, 0), (.float32, .big, 0), (.float64, .little, 1e-7), (.float64, .big, 1e-7),
        (.uLaw, .little, 0.03), (.aLaw, .little, 0.03), (.voxADPCM, .little, 0.08),
    ]

    @Test(arguments: 0..<cases.count)
    func rawImportDecodesEachEncoding(_ index: Int) async throws {
        let (encoding, order, tolerance) = Self.cases[index]
        let dir = try Fixture.directory()
        let left = Fixture.sine(300, rate: 8000, count: 4000, amplitude: 0.6)
        let right = Fixture.sine(700, rate: 8000, count: 4000, amplitude: 0.3)
        let header = Data(repeating: 0xAB, count: 44)
        let url = dir.appending(path: "raw.bin")
        try (header + Self.encode([left, right], encoding, big: order == .big)).write(to: url)
        let settings = RawImportSettings(encoding: encoding, byteOrder: order, channelCount: 2, sampleRate: 8000, startOffset: 44)
        let store = try BlockStore.temporary()
        let audio = try await AudioImport.importRaw(from: url, settings: settings, store: store)
        let out = try Fixture.read(audio, store: store)
        #expect(out.count == 2)
        #expect(out[0].count == 4000, "\(encoding)")
        #expect(audio.sampleRate == 8000)
        // ADPCM needs a few samples to converge; compare after the warm-up.
        let skip = encoding == .voxADPCM ? 200 : 0
        for (c, original) in [left, right].enumerated() {
            let maxError = zip(original, out[c]).dropFirst(skip).map { abs($0 - $1) }.max() ?? 1
            #expect(Double(maxError) <= tolerance + 1e-6, "\(encoding) \(order) ch\(c): max error \(maxError)")
        }
    }

    @Test func rawImportHonoursAmountPercent() async throws {
        let dir = try Fixture.directory()
        let url = dir.appending(path: "half.raw")
        try Self.encode([Fixture.sine(100, rate: 8000, count: 1000)], .int16, big: false).write(to: url)
        let store = try BlockStore.temporary()
        let audio = try await AudioImport.importRaw(from: url, settings: RawImportSettings(encoding: .int16, sampleRate: 8000, amountPercent: 50), store: store)
        #expect(audio.frameCount == 500)
    }

    @Test func guessFindsBigEndianStereo16Bit() throws {
        let dir = try Fixture.directory()
        let left = Fixture.sine(440, rate: 44_100, count: 20_000, amplitude: 0.5)
        let right = Fixture.sine(660, rate: 44_100, count: 20_000, amplitude: 0.4, phase: 1)
        let url = dir.appending(path: "guess.raw")
        try Self.encode([left, right], .int16, big: true).write(to: url)
        let g = AudioImport.guessRawSettings(for: url)
        #expect(g.encoding == .int16)
        #expect(g.byteOrder == .big)
        #expect(g.channelCount == 2)
    }

    @Test func guessFindsMonoFloatAndULaw() throws {
        let dir = try Fixture.directory()
        let tone = Fixture.sine(523, rate: 44_100, count: 20_000, amplitude: 0.5)
        let floatURL = dir.appending(path: "f.raw")
        try Self.encode([tone], .float32, big: false).write(to: floatURL)
        let f = AudioImport.guessRawSettings(for: floatURL)
        #expect(f.encoding == .float32 && f.byteOrder == .little && f.channelCount == 1, "\(f)")
        let muURL = dir.appending(path: "u.raw")
        try Self.encode([tone], .uLaw, big: false).write(to: muURL)
        let u = AudioImport.guessRawSettings(for: muURL)
        #expect(u.encoding == .uLaw && u.channelCount == 1)
    }

    @Test func g711RoundTripsAreMonotonic() {
        var previous = Int16.min
        for code in 0..<128 {
            let v = RawCodecs.uLawToLinear(UInt8(code))
            #expect(v >= previous)
            previous = v
        }
        for s: Int16 in [-32000, -1000, -10, 0, 10, 1000, 32000] {
            #expect(abs(Int(RawCodecs.uLawToLinear(RawCodecs.linearToULaw(s))) - Int(s)) <= max(8, abs(Int(s)) / 16))
            #expect(abs(Int(RawCodecs.aLawToLinear(RawCodecs.linearToALaw(s))) - Int(s)) <= max(16, abs(Int(s)) / 16))
        }
    }
}
