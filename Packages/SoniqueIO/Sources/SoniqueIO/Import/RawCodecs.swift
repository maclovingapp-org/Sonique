import Foundation

/// Settings for headerless ("raw") audio import, mirroring Audacity's Import Raw Data dialog.
public struct RawImportSettings: Codable, Sendable, Hashable {
    public enum Encoding: String, Codable, Sendable, CaseIterable {
        case int8, uint8, int16, int24, int32, float32, float64, uLaw, aLaw, voxADPCM

        public var displayName: String {
            switch self {
            case .int8: "Signed 8-bit PCM"
            case .uint8: "Unsigned 8-bit PCM"
            case .int16: "Signed 16-bit PCM"
            case .int24: "Signed 24-bit PCM"
            case .int32: "Signed 32-bit PCM"
            case .float32: "32-bit float"
            case .float64: "64-bit float"
            case .uLaw: "U-Law"
            case .aLaw: "A-Law"
            case .voxADPCM: "VOX ADPCM"
            }
        }

        /// Bytes per sample (VOX packs two samples per byte).
        public var bytesPerSample: Double {
            switch self {
            case .int8, .uint8, .uLaw, .aLaw: 1
            case .int16: 2
            case .int24: 3
            case .int32, .float32: 4
            case .float64: 8
            case .voxADPCM: 0.5
            }
        }
    }

    public enum ByteOrder: String, Codable, Sendable, CaseIterable { case little, big }

    public var encoding: Encoding
    public var byteOrder: ByteOrder
    public var channelCount: Int
    public var sampleRate: Double
    /// Bytes to skip at the start of the file.
    public var startOffset: Int
    /// Percentage (0–100) of the remaining file to import.
    public var amountPercent: Double

    /// Settings for a raw import; offset and amount are clamped to valid ranges.
    public init(encoding: Encoding = .int16, byteOrder: ByteOrder = .little, channelCount: Int = 1,
                sampleRate: Double = 44_100, startOffset: Int = 0, amountPercent: Double = 100) {
        self.encoding = encoding
        self.byteOrder = byteOrder
        self.channelCount = max(1, channelCount)
        self.sampleRate = sampleRate
        self.startOffset = max(0, startOffset)
        self.amountPercent = min(max(amountPercent, 0), 100)
    }
}

/// Sample decoders for raw data (G.711, Dialogic/OKI VOX ADPCM, PCM of all widths).
enum RawCodecs {
    // MARK: G.711

    static func uLawToLinear(_ byte: UInt8) -> Int16 {
        let u = ~byte
        let exponent = Int((u >> 4) & 7)
        let mantissa = Int(u & 0x0F)
        let magnitude = (((mantissa << 3) + 0x84) << exponent) - 0x84
        return Int16(u & 0x80 != 0 ? -magnitude : magnitude)
    }

    static func linearToULaw(_ sample: Int16) -> UInt8 {
        let bias = 0x84
        var s = Int(sample)
        let sign: UInt8 = s < 0 ? 0x80 : 0
        if s < 0 { s = -s }
        s = min(s, 32_635) + bias
        var exponent = 7
        var mask = 0x4000
        while exponent > 0 && s & mask == 0 {
            exponent -= 1
            mask >>= 1
        }
        let mantissa = (s >> (exponent + 3)) & 0x0F
        return ~(sign | UInt8(exponent << 4) | UInt8(mantissa))
    }

    static func aLawToLinear(_ byte: UInt8) -> Int16 {
        let a = byte ^ 0x55
        var t = Int(a & 0x0F) << 4
        let segment = Int((a & 0x70) >> 4)
        switch segment {
        case 0: t += 8
        case 1: t += 0x108
        default:
            t += 0x108
            t <<= segment - 1
        }
        return Int16(a & 0x80 != 0 ? t : -t)
    }

    static func linearToALaw(_ sample: Int16) -> UInt8 {
        var s = Int(sample) >> 3
        var mask: UInt8 = 0xD5
        if s < 0 {
            mask = 0x55
            s = -s - 1
        }
        let ends = [0x1F, 0x3F, 0x7F, 0xFF, 0x1FF, 0x3FF, 0x7FF, 0xFFF]
        guard let segment = ends.firstIndex(where: { s <= $0 }) else { return 0x7F ^ mask }
        var a = UInt8(segment << 4)
        a |= segment < 2 ? UInt8((s >> 1) & 0x0F) : UInt8((s >> segment) & 0x0F)
        return a ^ mask
    }

    // MARK: VOX ADPCM

    static let voxSteps: [Int] = [
        16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190,
        209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552,
    ]
    static let voxIndexAdjust: [Int] = [-1, -1, -1, -1, 2, 4, 6, 8]

    /// Dialogic/OKI ADPCM state for one channel (12-bit output).
    struct VoxState {
        var predictor = 0
        var index = 0

        mutating func decode(_ nibble: UInt8) -> Int {
            let step = RawCodecs.voxSteps[index]
            var diff = step >> 3
            if nibble & 1 != 0 { diff += step >> 2 }
            if nibble & 2 != 0 { diff += step >> 1 }
            if nibble & 4 != 0 { diff += step }
            if nibble & 8 != 0 { diff = -diff }
            predictor = min(max(predictor + diff, -2048), 2047)
            index = min(max(index + RawCodecs.voxIndexAdjust[Int(nibble & 7)], 0), 48)
            return predictor
        }

        mutating func encode(_ sample: Int) -> UInt8 {
            let step = RawCodecs.voxSteps[index]
            var diff = sample - predictor
            var nibble: UInt8 = 0
            if diff < 0 {
                nibble = 8
                diff = -diff
            }
            if diff >= step { nibble |= 4; diff -= step }
            if diff >= step >> 1 { nibble |= 2; diff -= step >> 1 }
            if diff >= step >> 2 { nibble |= 1 }
            _ = decode(nibble)
            return nibble
        }
    }

    // MARK: PCM

    /// Decodes `frames` interleaved frames from `bytes` into planar floats. VOX state is carried across calls.
    static func decode(_ bytes: UnsafeRawBufferPointer, settings s: RawImportSettings, frames: Int, into out: inout [[Float]], vox: inout [VoxState]) {
        let ch = s.channelCount
        let big = s.byteOrder == .big
        let p = bytes.bindMemory(to: UInt8.self)
        func u(_ i: Int) -> UInt32 { UInt32(p[i]) }
        for c in 0..<ch where out[c].count < frames { out[c] = [Float](repeating: 0, count: frames) }
        switch s.encoding {
        case .voxADPCM:
            for f in 0..<frames {
                for c in 0..<ch {
                    let n = f * ch + c
                    let byte = p[n / 2]
                    let nibble = n % 2 == 0 ? byte >> 4 : byte & 0x0F
                    out[c][f] = Float(vox[c].decode(nibble)) / 2048
                }
            }
        default:
            let bps = Int(s.encoding.bytesPerSample)
            for f in 0..<frames {
                for c in 0..<ch {
                    let i = (f * ch + c) * bps
                    let v: Float
                    switch s.encoding {
                    case .int8: v = Float(Int8(bitPattern: p[i])) / 128
                    case .uint8: v = (Float(p[i]) - 128) / 128
                    case .uLaw: v = Float(uLawToLinear(p[i])) / 32768
                    case .aLaw: v = Float(aLawToLinear(p[i])) / 32768
                    case .int16:
                        let w = big ? (u(i) << 8 | u(i + 1)) : (u(i + 1) << 8 | u(i))
                        v = Float(Int16(truncatingIfNeeded: w)) / 32768
                    case .int24:
                        let w = big ? (u(i) << 24 | u(i + 1) << 16 | u(i + 2) << 8) : (u(i + 2) << 24 | u(i + 1) << 16 | u(i) << 8)
                        v = Float(Int32(bitPattern: w) >> 8) / 8_388_608
                    case .int32:
                        let w = big ? (u(i) << 24 | u(i + 1) << 16 | u(i + 2) << 8 | u(i + 3)) : (u(i + 3) << 24 | u(i + 2) << 16 | u(i + 1) << 8 | u(i))
                        v = Float(Double(Int32(bitPattern: w)) / 2_147_483_648)
                    case .float32:
                        let w = big ? (u(i) << 24 | u(i + 1) << 16 | u(i + 2) << 8 | u(i + 3)) : (u(i + 3) << 24 | u(i + 2) << 16 | u(i + 1) << 8 | u(i))
                        v = Float(bitPattern: w)
                    case .float64:
                        var w: UInt64 = 0
                        for k in 0..<8 { w |= UInt64(p[i + k]) << UInt64(big ? (56 - 8 * k) : 8 * k) }
                        v = Float(Double(bitPattern: w))
                    case .voxADPCM: v = 0
                    }
                    out[c][f] = v
                }
            }
        }
    }
}
