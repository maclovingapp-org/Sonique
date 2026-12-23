import AudioToolbox
import Foundation
import SoniqueCore
import SoniqueDSP

/// Encodes with Core Audio's `ExtAudioFile`: CAF (PCM), FLAC, ALAC (M4A), AAC (M4A) and AMR-NB.
/// Metadata is added afterwards: CAF info chunk, FLAC metadata blocks, or MP4 atoms + chapter track.
final class CoreAudioEncoder: EncoderBackend {
    private let url: URL
    private let settings: ExportSettings
    private let channels: Int
    private let metadata: ProjectMetadata
    private let chapters: [ChapterMark]
    private var ref: ExtAudioFileRef?
    private var quantizer: Quantizer?
    private let integerBits: Int?
    private var ints: [Int32] = []
    private let bufferList: UnsafeMutableAudioBufferListPointer

    init(url: URL, settings: ExportSettings, channels: Int, sampleRate: Double, metadata: ProjectMetadata, chapters: [ChapterMark]) throws {
        self.url = url
        self.settings = settings
        self.channels = channels
        self.metadata = metadata
        self.chapters = chapters
        integerBits = settings.integerBitDepth
        if let bits = integerBits {
            quantizer = Quantizer(bits: bits, dither: settings.dither, channels: channels, sampleRate: sampleRate)
        }
        bufferList = AudioBufferList.allocate(maximumBuffers: channels)

        let (fileType, dest) = try CoreAudioEncoder.destination(settings, channels: channels, sampleRate: sampleRate)
        var destFormat = dest
        var created: ExtAudioFileRef?
        try? FileManager.default.removeItem(at: url)
        var status = OSStatus(0)
        if channels > 2 {
            var layout = AudioChannelLayout()
            layout.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelBitmap
            layout.mChannelBitmap = AudioChannelBitmap(rawValue: WAVLayout.channelMask(channels))
            status = ExtAudioFileCreateWithURL(url as CFURL, fileType, &destFormat, &layout, AudioFileFlags.eraseFile.rawValue, &created)
        }
        if channels <= 2 || status != noErr {
            status = ExtAudioFileCreateWithURL(url as CFURL, fileType, &destFormat, nil, AudioFileFlags.eraseFile.rawValue, &created)
        }
        try caCheck(status, "Creating \(settings.format.displayName) file")
        guard let created else { throw SoniqueIOError.writeFailed(url.lastPathComponent) }
        ref = created

        var client = integerBits != nil
            ? AudioStreamBasicDescription.interleavedPCM(sampleRate: sampleRate, channels: channels, bits: 32, float: false)
            : AudioStreamBasicDescription.planarFloat(sampleRate: sampleRate, channels: channels)
        try caCheck(ExtAudioFileSetProperty(created, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client),
                    "Setting the encoder input format")
        configureCodec(created)
    }

    deinit {
        if let ref { ExtAudioFileDispose(ref) }
        free(bufferList.unsafeMutablePointer)
    }

    static func destination(_ s: ExportSettings, channels: Int, sampleRate: Double) throws -> (AudioFileTypeID, AudioStreamBasicDescription) {
        func losslessFlag(_ bits: Int) -> AudioFormatFlags {
            bits == 16 ? kAppleLosslessFormatFlag_16BitSourceData : kAppleLosslessFormatFlag_24BitSourceData
        }
        switch s.format {
        case .caf:
            return (kAudioFileCAFType, .interleavedPCM(sampleRate: sampleRate, channels: channels, bits: s.pcmFormat.bitDepth, float: s.pcmFormat.isFloat))
        case .flac:
            return (kAudioFileFLACType, .compressed(kAudioFormatFLAC, sampleRate: sampleRate, channels: channels, flags: losslessFlag(s.integerBitDepth ?? 24)))
        case .alac:
            return (kAudioFileM4AType, .compressed(kAudioFormatAppleLossless, sampleRate: sampleRate, channels: channels, flags: losslessFlag(s.integerBitDepth ?? 24)))
        case .aac:
            return (kAudioFileM4AType, .compressed(kAudioFormatMPEG4AAC, sampleRate: sampleRate, channels: channels))
        case .amr:
            return (kAudioFileAMRType, .compressed(kAudioFormatAMR, sampleRate: 8000, channels: 1))
        default:
            throw SoniqueIOError.invalidSettings("\(s.format.displayName) is not a Core Audio format")
        }
    }

    private func configureCodec(_ file: ExtAudioFileRef) {
        var converter: AudioConverterRef?
        var size = UInt32(MemoryLayout<AudioConverterRef?>.size)
        guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioConverter, &size, &converter) == noErr, let converter else { return }
        func set(_ property: AudioConverterPropertyID, _ value: UInt32) {
            var v = value
            AudioConverterSetProperty(converter, property, UInt32(MemoryLayout<UInt32>.size), &v)
        }
        set(kAudioConverterSampleRateConverterComplexity, settings.highQualityResampling ? kAudioConverterSampleRateConverterComplexity_Mastering : kAudioConverterSampleRateConverterComplexity_Normal)
        set(kAudioConverterSampleRateConverterQuality, kAudioConverterQuality_Max)
        switch settings.format {
        case .aac:
            set(kAudioConverterCodecQuality, kAudioConverterQuality_Max)
            if settings.aacMode == .vbr {
                set(kAudioCodecPropertyBitRateControlMode, kAudioCodecBitRateControlMode_Variable)
                set(kAudioCodecPropertySoundQualityForVBR, UInt32(min(max(settings.aacVBRQuality, 0), 127)))
            } else {
                set(kAudioCodecPropertyBitRateControlMode, kAudioCodecBitRateControlMode_Constant)
                set(kAudioConverterEncodeBitRate, UInt32(settings.aacBitrate * 1000))
            }
        case .flac:
            // Core Audio's FLAC encoder takes the libFLAC compression level (0–8) as its codec quality
            // (values above 8 fall back to its default, level 5).
            set(kAudioConverterCodecQuality, UInt32(min(max(settings.flacLevel, 0), 8)))
        default:
            break
        }
        var config: Unmanaged<CFArray>?
        ExtAudioFileSetProperty(file, kExtAudioFileProperty_ConverterConfig, UInt32(MemoryLayout<CFArray?>.size), &config)
    }

    func encode(_ input: [UnsafePointer<Float>], frames n: Int) throws {
        guard let ref, n > 0 else { return }
        if let bits = integerBits {
            let count = n * channels
            if ints.count < count { ints = [Int32](repeating: 0, count: count) }
            let shift = Int32(32 - bits)
            try ints.withUnsafeMutableBufferPointer { buf in
                for c in 0..<channels { quantizer?.quantize(input[c], channel: c, count: n, into: buf.base + c, step: channels) }
                for i in 0..<count { buf[i] = buf[i] << shift }
                bufferList.unsafeMutablePointer.pointee.mNumberBuffers = 1
                bufferList[0] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(count * 4), mData: UnsafeMutableRawPointer(buf.base))
                try caCheck(ExtAudioFileWrite(ref, UInt32(n), bufferList.unsafeMutablePointer), "Encoding \(settings.format.displayName)")
            }
        } else {
            bufferList.unsafeMutablePointer.pointee.mNumberBuffers = UInt32(channels)
            for c in 0..<channels {
                bufferList[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: UnsafeMutableRawPointer(mutating: input[c]))
            }
            try caCheck(ExtAudioFileWrite(ref, UInt32(n), bufferList.unsafeMutablePointer), "Encoding \(settings.format.displayName)")
        }
    }

    func finish() throws {
        guard let file = ref else { return }
        if settings.format == .caf, !metadata.isEmpty {
            var fileID: AudioFileID?
            var size = UInt32(MemoryLayout<AudioFileID?>.size)
            if ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioFile, &size, &fileID) == noErr, let fileID {
                MetadataIO.writeCoreAudioInfo(metadata, to: fileID)
            }
        }
        let status = ExtAudioFileDispose(file)
        ref = nil
        try caCheck(status, "Finishing \(settings.format.displayName) file")
        switch settings.format {
        case .flac: try FLACMetadata.write(to: url, metadata: metadata, chapters: chapters)
        case .aac, .alac:
            if !metadata.isEmpty || !chapters.isEmpty { try MP4Writer.apply(to: url, metadata: metadata, chapters: chapters) }
        default: break
        }
    }

    func abort() {
        if let ref { ExtAudioFileDispose(ref) }
        ref = nil
        try? FileManager.default.removeItem(at: url)
    }
}
