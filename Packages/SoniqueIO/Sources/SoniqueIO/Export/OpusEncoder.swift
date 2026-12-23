import AudioToolbox
import Foundation
import SoniqueCore
import SoniqueDSP

/// Opus in Ogg: Core Audio's Opus encoder (`AudioConverter`) muxed by our own libogg writer with
/// `OpusHead` (pre-skip = encoder priming) and `OpusTags`, granule positions per RFC 7845.
final class OpusEncoder: EncoderBackend {
    private let url: URL
    private let handle: FileHandle
    private let converter: AudioConverterRef
    private let channels: Int
    private let ogg: OggPageWriter
    private let input: SRCInputState
    private let maxPacketSize: Int
    private let packetsPerCall = 16
    private var output: [UInt8]
    private var descriptions: [AudioStreamPacketDescription]
    private let bufferList = AudioBufferList.allocate(maximumBuffers: 1)
    let preSkip: Int
    private var inputFrames: Int64 = 0
    private var granule: Int64 = 0
    private var pending: (data: Data, granule: Int64)?

    init(url: URL, settings s: ExportSettings, channels: Int, metadata: ProjectMetadata, chapters: [ChapterMark]) throws {
        guard CodecAvailability.canEncode(kAudioFormatOpus) else { throw SoniqueIOError.encoderUnavailable("Opus") }
        self.url = url
        self.channels = channels
        let framesPerPacket: UInt32 = s.opusApplication == .lowdelay ? 480 : 960
        var src = AudioStreamBasicDescription.planarFloat(sampleRate: 48_000, channels: channels)
        var dst = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
                                              mFramesPerPacket: framesPerPacket, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels),
                                              mBitsPerChannel: 0, mReserved: 0)
        var ref: AudioConverterRef?
        try caCheck(AudioConverterNew(&src, &dst, &ref), "Creating the Opus encoder")
        guard let ref else { throw SoniqueIOError.encoderUnavailable("Opus") }
        converter = ref
        func set(_ p: AudioConverterPropertyID, _ v: UInt32) {
            var value = v
            AudioConverterSetProperty(ref, p, UInt32(MemoryLayout<UInt32>.size), &value)
        }
        set(kAudioCodecPropertyBitRateControlMode, s.opusVBR ? kAudioCodecBitRateControlMode_Variable : kAudioCodecBitRateControlMode_Constant)
        set(kAudioConverterEncodeBitRate, UInt32(min(max(s.opusBitrate, 6), 510) * 1000))
        if s.opusApplication == .lowdelay { set(kAudioCodecPropertyDelayMode, kAudioCodecDelayMode_Minimum) }
        var prime = AudioConverterPrimeInfo()
        var size = UInt32(MemoryLayout<AudioConverterPrimeInfo>.size)
        AudioConverterGetProperty(ref, kAudioConverterPrimeInfo, &size, &prime)
        preSkip = Int(prime.leadingFrames)
        var maxSize: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        AudioConverterGetProperty(ref, kAudioConverterPropertyMaximumOutputPacketSize, &size, &maxSize)
        maxPacketSize = Int(max(maxSize, 1500))
        output = [UInt8](repeating: 0, count: maxPacketSize * packetsPerCall)
        descriptions = [AudioStreamPacketDescription](repeating: AudioStreamPacketDescription(), count: packetsPerCall)
        input = SRCInputState(channels: channels)

        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw SoniqueIOError.writeFailed(url.lastPathComponent) }
        handle = try FileHandle(forWritingTo: url)
        ogg = OggPageWriter(handle: handle, serial: Int32.random(in: 1...Int32.max))
        try ogg.write(OpusHead.encode(channels: channels, preSkip: preSkip, inputRate: 48_000), granule: 0, bos: true, flush: true)
        let tags = VorbisComments.encode(vendor: "Sonique (Core Audio Opus)", comments: VorbisComments.fields(for: metadata, chapters: chapters),
                                         magic: Data("OpusTags".utf8))
        try ogg.write(tags, granule: 0, flush: true)
    }

    deinit {
        AudioConverterDispose(converter)
        free(bufferList.unsafeMutablePointer)
    }

    func encode(_ channelPointers: [UnsafePointer<Float>], frames n: Int) throws {
        input.pointers = channelPointers
        input.frames = n
        input.offset = 0
        input.endOfStream = false
        inputFrames += Int64(n)
        try drain()
    }

    private func drain() throws {
        let context = Unmanaged.passUnretained(input).toOpaque()
        while true {
            var packets = UInt32(packetsPerCall)
            let status = output.withUnsafeMutableBytes { raw -> OSStatus in
                bufferList[0] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
                return descriptions.withUnsafeMutableBufferPointer { desc in
                    AudioConverterFillComplexBuffer(converter, srcInputProc, context, &packets, bufferList.unsafeMutablePointer, desc.baseAddress)
                }
            }
            for i in 0..<Int(packets) {
                let d = descriptions[i]
                let start = Int(d.mStartOffset)
                let packet = Data(output[start..<(start + Int(d.mDataByteSize))])
                granule += Int64(OpusPacket.sampleCount(packet))
                if let p = pending { try ogg.write(p.data, granule: p.granule) }
                pending = (packet, granule)
            }
            if status == SRCInputState.needMoreInput { return }
            try caCheck(status, "Encoding Opus")
            if packets == 0 { return }
        }
    }

    func finish() throws {
        input.pointers = []
        input.frames = 0
        input.offset = 0
        input.endOfStream = true
        try drain()
        if let p = pending {
            // End trimming: the last granule marks the true end of the audio.
            let end = Int64(preSkip) + inputFrames
            try ogg.write(p.data, granule: min(p.granule, max(end, p.granule - Int64(OpusPacket.sampleCount(p.data)))), eos: true)
        } else {
            try ogg.write(Data([0xF8, 0xFF, 0xFE]), granule: Int64(preSkip), eos: true)
        }
        pending = nil
        try handle.close()
    }

    func abort() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }
}
