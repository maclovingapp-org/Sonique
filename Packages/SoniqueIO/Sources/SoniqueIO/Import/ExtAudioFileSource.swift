import AudioToolbox
import Foundation
import SoniqueDSP

/// Decodes anything Core Audio's `ExtAudioFile` can open (WAV/RF64/W64, AIFF, CAF, FLAC, ALAC, AAC,
/// MP3, AC-3, AMR, Opus where supported) as planar Float32 at the file's native rate.
enum ExtAudioFileSource {
    static let chunkFrames = 131_072

    /// Opens the file; throws if Core Audio cannot read it.
    static func open(_ url: URL) throws -> ExtAudioFileRef {
        var ref: ExtAudioFileRef?
        try caCheck(ExtAudioFileOpenURL(url as CFURL, &ref), "Opening \(url.lastPathComponent)")
        guard let ref else { throw SoniqueIOError.unreadable(url.lastPathComponent) }
        return ref
    }

    static func fileFormat(_ ref: ExtAudioFileRef) throws -> AudioStreamBasicDescription {
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try caCheck(ExtAudioFileGetProperty(ref, kExtAudioFileProperty_FileDataFormat, &size, &asbd), "Reading the audio format")
        return asbd
    }

    static func frameLength(_ ref: ExtAudioFileRef) -> Int64 {
        var frames: Int64 = 0
        var size = UInt32(MemoryLayout<Int64>.size)
        ExtAudioFileGetProperty(ref, kExtAudioFileProperty_FileLengthFrames, &size, &frames)
        return max(frames, 0)
    }

    /// Core Audio's view of the file (format, codec, length, bit depth/rate). Nil if unreadable.
    static func probe(_ url: URL) -> AudioFileInfo? {
        guard let ref = try? open(url) else { return nil }
        defer { ExtAudioFileDispose(ref) }
        guard let asbd = try? fileFormat(ref), asbd.mSampleRate > 0, asbd.mChannelsPerFrame > 0 else { return nil }
        var fileID: AudioFileID?
        var size = UInt32(MemoryLayout<AudioFileID?>.size)
        ExtAudioFileGetProperty(ref, kExtAudioFileProperty_AudioFile, &size, &fileID)
        var formatName = url.pathExtension.uppercased()
        var bitRate: Int?
        var bitDepth: Int? = asbd.mBitsPerChannel > 0 ? Int(asbd.mBitsPerChannel) : nil
        if let fileID {
            var type: AudioFileTypeID = 0
            size = UInt32(MemoryLayout<AudioFileTypeID>.size)
            if AudioFileGetProperty(fileID, kAudioFilePropertyFileFormat, &size, &type) == noErr {
                formatName = containerName(type)
            }
            var rate: UInt32 = 0
            size = UInt32(MemoryLayout<UInt32>.size)
            if AudioFileGetProperty(fileID, kAudioFilePropertyBitRate, &size, &rate) == noErr, rate > 0 {
                bitRate = Int(rate)
            }
            var depth: Int32 = 0
            size = UInt32(MemoryLayout<Int32>.size)
            if AudioFileGetProperty(fileID, kAudioFilePropertySourceBitDepth, &size, &depth) == noErr, depth != 0 {
                bitDepth = Int(abs(depth))
            }
        }
        if asbd.mFormatID == kAudioFormatAppleLossless || asbd.mFormatID == kAudioFormatFLAC, bitDepth == nil || bitDepth == 0 {
            switch asbd.mFormatFlags {
            case kAppleLosslessFormatFlag_16BitSourceData: bitDepth = 16
            case kAppleLosslessFormatFlag_20BitSourceData: bitDepth = 20
            case kAppleLosslessFormatFlag_24BitSourceData: bitDepth = 24
            case kAppleLosslessFormatFlag_32BitSourceData: bitDepth = 32
            default: break
            }
        }
        let lossless = isLosslessFormat(asbd.mFormatID)
        return AudioFileInfo(url: url, formatName: formatName, codecName: codecDisplayName(asbd), sampleRate: asbd.mSampleRate,
                             channelCount: Int(asbd.mChannelsPerFrame), frameCount: frameLength(ref),
                             bitDepth: lossless ? bitDepth : nil, bitRate: lossless ? nil : bitRate, isLossless: lossless)
    }

    static func containerName(_ type: AudioFileTypeID) -> String {
        switch type {
        case kAudioFileWAVEType: "WAVE"
        case kAudioFileRF64Type: "RF64"
        case kAudioFileBW64Type: "BW64"
        case kAudioFileWave64Type: "Wave64"
        case kAudioFileAIFFType: "AIFF"
        case kAudioFileAIFCType: "AIFF-C"
        case kAudioFileCAFType: "CAF"
        case kAudioFileFLACType: "FLAC"
        case kAudioFileM4AType: "Apple MPEG-4 Audio"
        case kAudioFileMPEG4Type: "MPEG-4"
        case kAudioFileM4BType: "Apple MPEG-4 Audiobook"
        case kAudioFileMP3Type: "MPEG Layer 3"
        case kAudioFileAAC_ADTSType: "AAC ADTS"
        case kAudioFileAC3Type: "AC-3"
        case kAudioFileAMRType: "AMR"
        case kAudioFileLATMInLOASType: "LOAS"
        default: FourCC.string(type)
        }
    }

    /// Streams the whole file into `sink`, which must have been created with the file's rate and channels.
    static func decode(_ url: URL, makeSink: (_ channels: Int, _ rate: Double, _ frames: Int64) throws -> ImportSink) throws -> ImportSink {
        let ref = try open(url)
        defer { ExtAudioFileDispose(ref) }
        let fileFormat = try fileFormat(ref)
        let channels = Int(fileFormat.mChannelsPerFrame)
        var client = AudioStreamBasicDescription.planarFloat(sampleRate: fileFormat.mSampleRate, channels: channels)
        try caCheck(ExtAudioFileSetProperty(ref, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client),
                    "Setting the decode format")
        let sink = try makeSink(channels, fileFormat.mSampleRate, frameLength(ref))
        // Files may declare thousands of channels: keep the decode buffers a fixed total size.
        let chunkFrames = max(256, min(Self.chunkFrames, Self.chunkFrames * 8 / channels))
        let buffers = (0..<channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: chunkFrames) }
        defer { buffers.forEach { $0.deallocate() } }
        let abl = AudioBufferList.allocate(maximumBuffers: channels)
        defer { free(abl.unsafeMutablePointer) }
        let state = ioSignposter.beginInterval("ExtAudioFile decode")
        defer { ioSignposter.endInterval("ExtAudioFile decode", state) }
        while true {
            for c in 0..<channels {
                abl[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(chunkFrames * 4), mData: UnsafeMutableRawPointer(buffers[c]))
            }
            var frames = UInt32(chunkFrames)
            try caCheck(ExtAudioFileRead(ref, &frames, abl.unsafeMutablePointer), "Decoding \(url.lastPathComponent)")
            if frames == 0 { break }
            try sink.append(buffers.map { UnsafePointer($0) }, frames: Int(frames))
        }
        return sink
    }
}
