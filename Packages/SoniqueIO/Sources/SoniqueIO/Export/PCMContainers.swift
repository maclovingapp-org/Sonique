import Foundation

/// WAV/RF64 header construction. The header has a fixed length so the sample data offset never changes:
/// a 28-byte `JUNK` chunk reserves room for the `ds64` chunk that replaces it when the file exceeds 4 GB.
enum WAVLayout {
    static let pcmGUIDTail: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71]

    static func channelMask(_ channels: Int) -> UInt32 {
        switch channels {
        case 1: 0x4
        case 2: 0x3
        case 3: 0x7
        case 4: 0x33
        case 5: 0x37
        case 6: 0x3F
        case 7: 0x13F
        case 8: 0x63F
        default: 0
        }
    }

    /// `fmt ` chunk payload (PCM, IEEE float, or WAVE_FORMAT_EXTENSIBLE for > 2 channels or > 16-bit PCM).
    static func fmt(channels: Int, sampleRate: Double, bits: Int, isFloat: Bool) -> Data {
        var w = ByteWriter()
        let extensible = channels > 2 || (!isFloat && bits > 16)
        let tag: UInt16 = extensible ? 0xFFFE : (isFloat ? 3 : 1)
        let blockAlign = UInt16(channels * bits / 8)
        w.u16le(tag)
        w.u16le(UInt16(channels))
        w.u32le(UInt32(sampleRate.rounded()))
        w.u32le(UInt32(sampleRate.rounded()) * UInt32(blockAlign))
        w.u16le(blockAlign)
        w.u16le(UInt16(bits))
        if extensible {
            w.u16le(22)
            w.u16le(UInt16(bits))
            w.u32le(channelMask(channels))
            w.u16le(isFloat ? 3 : 1)
            w.bytes(pcmGUIDTail)
        } else if isFloat {
            w.u16le(0)
        }
        return w.data
    }

    static func chunk(_ id: String, _ payload: Data) -> Data {
        var w = ByteWriter()
        w.fourCC(id)
        w.u32le(UInt32(payload.count))
        w.bytes(payload)
        if payload.count & 1 == 1 { w.u8(0) }
        return w.data
    }

    /// Complete header up to and including the `data` chunk header.
    /// - Parameters:
    ///   - dataSize: bytes of sample data that follow.
    ///   - trailingSize: bytes of chunks written after the sample data (including padding).
    ///   - forceRF64: always use the RF64 form (tests).
    static func header(channels: Int, sampleRate: Double, bits: Int, isFloat: Bool, dataSize: UInt64,
                       trailingSize: UInt64 = 0, bext: Data? = nil, forceRF64: Bool = false) -> Data {
        let fmtChunk = chunk("fmt ", fmt(channels: channels, sampleRate: sampleRate, bits: bits, isFloat: isFloat))
        let bextChunk = bext.map { chunk("bext", $0) } ?? Data()
        let headerSize = UInt64(12 + 36 + fmtChunk.count + bextChunk.count + 8)
        let riffSize = headerSize - 8 + dataSize + (dataSize & 1) + trailingSize
        let rf64 = forceRF64 || riffSize > UInt64(UInt32.max)
        var w = ByteWriter()
        w.fourCC(rf64 ? "RF64" : "RIFF")
        w.u32le(rf64 ? 0xFFFF_FFFF : UInt32(riffSize))
        w.fourCC("WAVE")
        if rf64 {
            w.fourCC("ds64")
            w.u32le(28)
            w.u64le(riffSize)
            w.u64le(dataSize)
            let blockAlign = UInt64(channels * bits / 8)
            w.u64le(blockAlign > 0 ? dataSize / blockAlign : 0)
            w.u32le(0)
        } else {
            w.fourCC("JUNK")
            w.u32le(28)
            w.zeros(28)
        }
        w.bytes(fmtChunk)
        w.bytes(bextChunk)
        w.fourCC("data")
        w.u32le(rf64 ? 0xFFFF_FFFF : UInt32(dataSize))
        return w.data
    }
}

/// AIFF / AIFF-C header construction (big-endian).
enum AIFFLayout {
    static func header(channels: Int, sampleRate: Double, bits: Int, isFloat: Bool, frames: UInt64, trailingSize: UInt64) -> Data {
        var comm = ByteWriter()
        comm.u16be(UInt16(channels))
        comm.u32be(UInt32(min(frames, UInt64(UInt32.max))))
        comm.u16be(UInt16(bits))
        comm.bytes(Extended80.encode(sampleRate))
        if isFloat {
            comm.fourCC("fl32")
            let name = Data("32-bit floating point".utf8)
            comm.u8(UInt8(name.count))
            comm.bytes(name)
            if (name.count + 1) & 1 == 1 { comm.u8(0) }
        }
        let dataSize = frames * UInt64(channels * bits / 8)
        var w = ByteWriter()
        let commChunk = comm.data
        let fverSize: UInt64 = isFloat ? 12 : 0
        let formSize = 4 + fverSize + 8 + UInt64(commChunk.count) + UInt64(commChunk.count & 1) + 16 + dataSize + (dataSize & 1) + trailingSize
        w.fourCC("FORM")
        w.u32be(UInt32(min(formSize, UInt64(UInt32.max))))
        w.fourCC(isFloat ? "AIFC" : "AIFF")
        if isFloat {
            w.fourCC("FVER")
            w.u32be(4)
            w.u32be(0xA280_5140)
        }
        w.fourCC("COMM")
        w.u32be(UInt32(commChunk.count))
        w.bytes(commChunk)
        if commChunk.count & 1 == 1 { w.u8(0) }
        w.fourCC("SSND")
        w.u32be(UInt32(min(dataSize + 8, UInt64(UInt32.max))))
        w.u32be(0)
        w.u32be(0)
        return w.data
    }
}
