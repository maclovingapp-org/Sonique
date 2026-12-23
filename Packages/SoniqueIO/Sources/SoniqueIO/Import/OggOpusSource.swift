import AudioToolbox
import Foundation
import SoniqueCore
import SoniqueDSP

/// Opus packet helpers (RFC 6716 §3.1).
enum OpusPacket {
    /// Samples at 48 kHz in one Opus packet, from its TOC byte(s).
    static func sampleCount(_ packet: Data) -> Int {
        guard let toc = packet.first else { return 0 }
        let config = Int(toc >> 3)
        let frame: Int
        switch config {
        case 0...11: frame = [480, 960, 1920, 2880][config % 4]
        case 12...15: frame = [480, 960][config % 2]
        default: frame = [120, 240, 480, 960][config % 4]
        }
        let frames: Int
        switch toc & 3 {
        case 0: frames = 1
        case 1, 2: frames = 2
        default: frames = packet.count > 1 ? Int(packet[packet.startIndex + 1] & 0x3F) : 0
        }
        return frame * frames
    }
}

/// Parsed `OpusHead` identification header (RFC 7845 §5.1).
struct OpusHead {
    var channels: Int
    var preSkip: Int
    var inputSampleRate: Int
    var outputGainDB: Double
    var mappingFamily: Int

    init?(_ d: Data) {
        guard d.count >= 19, d.prefix(8) == Data("OpusHead".utf8) else { return nil }
        var r = ByteReader(d, offset: 8)
        _ = r.u8()
        channels = Int(r.u8())
        preSkip = Int(r.u16le())
        inputSampleRate = Int(r.u32le())
        outputGainDB = Double(Int16(bitPattern: r.u16le())) / 256
        mappingFamily = Int(r.u8())
    }

    static func encode(channels: Int, preSkip: Int, inputRate: Int) -> Data {
        var w = ByteWriter()
        w.bytes(Data("OpusHead".utf8))
        w.u8(1)
        w.u8(UInt8(channels))
        w.u16le(UInt16(preSkip))
        w.u32le(UInt32(inputRate))
        w.u16le(0)
        w.u8(0)
        return w.data
    }
}

/// Decodes Ogg Opus: libogg demux + Core Audio's Opus decoder (`AudioConverter`, `kAudioFormatOpus`).
enum OggOpusSource {
    struct Header {
        var head: OpusHead
        var tags: [(String, String)]
        var vendor: String
    }

    static func readHeader(_ reader: OggPacketReader) throws -> Header {
        guard let first = try reader.next(), let head = OpusHead(first.data) else { throw SoniqueIOError.corrupt("missing OpusHead") }
        guard let second = try reader.next() else { throw SoniqueIOError.corrupt("missing OpusTags") }
        let parsed = VorbisComments.parse(second.data, magic: Data("OpusTags".utf8))
        return Header(head: head, tags: parsed?.comments ?? [], vendor: parsed?.vendor ?? "")
    }

    static func probe(_ url: URL) throws -> AudioFileInfo {
        let reader = try OggPacketReader(url: url)
        let header = try readHeader(reader)
        let total = max(0, (OggPacketReader.lastGranule(url: url) ?? 0) - Int64(header.head.preSkip))
        let (meta, chapters) = VorbisComments.metadata(from: header.tags)
        let size = reader.fileSize
        let seconds = Double(total) / 48_000
        return AudioFileInfo(url: url, formatName: "Ogg", codecName: "Opus", sampleRate: 48_000, channelCount: header.head.channels,
                             frameCount: total, bitRate: seconds > 0 ? Int(Double(size * 8) / seconds) : nil, isLossless: false,
                             metadata: meta, chapters: chapters)
    }

    static func decode(_ url: URL, makeSink: (_ channels: Int, _ rate: Double, _ frames: Int64) throws -> ImportSink) throws -> ImportSink {
        let reader = try OggPacketReader(url: url)
        let header = try readHeader(reader)
        guard header.head.mappingFamily == 0, (1...2).contains(header.head.channels) else {
            throw SoniqueIOError.unsupportedFormat("multichannel Opus (mapping family \(header.head.mappingFamily))")
        }
        guard CodecAvailability.canDecode(kAudioFormatOpus) else { throw SoniqueIOError.unsupportedFormat("Opus (no decoder)") }
        let channels = header.head.channels
        let lastGranule = OggPacketReader.lastGranule(url: url) ?? 0
        let total = max(0, lastGranule - Int64(header.head.preSkip))
        let sink = try makeSink(channels, 48_000, total)
        let decoder = try OpusPacketDecoder(channels: channels)
        var toSkip = header.head.preSkip
        var remaining = total > 0 ? total : Int64.max
        let gain = Float(pow(10, header.head.outputGainDB / 20))
        var firstPacket = true
        while let packet = try reader.next() {
            guard !packet.data.isEmpty else { continue }
            let packetSamples = OpusPacket.sampleCount(packet.data)
            try decoder.decode(packet.data) { planar, frames in
                if firstPacket {
                    // Core Audio's Opus decoder already drops its own 120-sample (2.5 ms) decoder delay
                    // from the first packet; only the remainder of the pre-skip is left for us.
                    firstPacket = false
                    toSkip = max(0, toSkip - max(0, packetSamples - frames))
                }
                var start = 0
                if toSkip > 0 {
                    start = min(toSkip, frames)
                    toSkip -= start
                }
                let n = Int(min(Int64(frames - start), remaining))
                guard n > 0 else { return }
                remaining -= Int64(n)
                if gain != 1 { for p in planar { VectorOps.scale(p + start, n, by: gain) } }
                try sink.append(planar.map { UnsafePointer($0 + start) }, frames: n)
            }
        }
        return sink
    }
}

/// Decodes individual Opus packets to planar Float32 at 48 kHz with `AudioConverter`.
final class OpusPacketDecoder {
    private let converter: AudioConverterRef
    private let channels: Int
    private let maxFrames = 5760
    private let outputs: [UnsafeMutablePointer<Float>]
    private let bufferList: UnsafeMutableAudioBufferListPointer
    private let input = PacketInputState()

    init(channels: Int) throws {
        self.channels = channels
        var src = AudioStreamBasicDescription.compressed(kAudioFormatOpus, sampleRate: 48_000, channels: channels, framesPerPacket: 960)
        var dst = AudioStreamBasicDescription.planarFloat(sampleRate: 48_000, channels: channels)
        var ref: AudioConverterRef?
        try caCheck(AudioConverterNew(&src, &dst, &ref), "Creating the Opus decoder")
        guard let ref else { throw SoniqueIOError.coreAudio("Creating the Opus decoder", -1) }
        converter = ref
        outputs = (0..<channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: 5760) }
        bufferList = AudioBufferList.allocate(maximumBuffers: channels)
        input.channels = UInt32(channels)
    }

    deinit {
        AudioConverterDispose(converter)
        outputs.forEach { $0.deallocate() }
        free(bufferList.unsafeMutablePointer)
    }

    /// Decodes one packet; `emit` receives planar output (mutable, so callers may apply gain in place).
    func decode(_ packet: Data, emit: ([UnsafeMutablePointer<Float>], Int) throws -> Void) throws {
        input.load(packet, frames: OpusPacket.sampleCount(packet))
        let context = Unmanaged.passUnretained(input).toOpaque()
        while true {
            for c in 0..<channels {
                bufferList[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(maxFrames * 4), mData: UnsafeMutableRawPointer(outputs[c]))
            }
            var frames = UInt32(maxFrames)
            let status = AudioConverterFillComplexBuffer(converter, packetInputProc, context, &frames, bufferList.unsafeMutablePointer, nil)
            if frames > 0 { try emit(outputs, Int(frames)) }
            if status == SRCInputState.needMoreInput || frames == 0 { return }
            try caCheck(status, "Decoding Opus")
        }
    }
}

/// One compressed packet waiting to be consumed by an `AudioConverter` input callback.
final class PacketInputState {
    private(set) var bytes: UnsafeMutableRawPointer = .allocate(byteCount: 1, alignment: 16)
    private var capacity = 1
    var size = 0
    var pending = false
    var description = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: 1)
    var channels: UInt32 = 1

    func load(_ d: Data, frames: Int) {
        if d.count > capacity {
            bytes.deallocate()
            capacity = d.count
            bytes = .allocate(byteCount: capacity, alignment: 16)
        }
        d.withUnsafeBytes { raw in if let b = raw.baseAddress { bytes.copyMemory(from: b, byteCount: d.count) } }
        size = d.count
        description.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: UInt32(frames), mDataByteSize: UInt32(d.count))
        pending = true
    }

    deinit {
        bytes.deallocate()
        description.deallocate()
    }
}

let packetInputProc: AudioConverterComplexInputDataProc = { _, ioPackets, ioData, outDesc, userData in
    guard let userData else { return -1 }
    let state = Unmanaged<PacketInputState>.fromOpaque(userData).takeUnretainedValue()
    guard state.pending else {
        ioPackets.pointee = 0
        return SRCInputState.needMoreInput
    }
    state.pending = false
    ioData.pointee.mNumberBuffers = 1
    ioData.pointee.mBuffers.mData = state.bytes
    ioData.pointee.mBuffers.mDataByteSize = UInt32(state.size)
    ioData.pointee.mBuffers.mNumberChannels = state.channels
    outDesc?.pointee = state.description
    ioPackets.pointee = 1
    return noErr
}
