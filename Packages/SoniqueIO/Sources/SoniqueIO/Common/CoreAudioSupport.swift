import AudioToolbox
import Foundation
import os

/// Four-character-code helpers for Core Audio status and format IDs.
enum FourCC {
    static func code(_ s: String) -> UInt32 {
        s.utf8.prefix(4).reduce(0) { ($0 << 8) | UInt32($1) }
    }

    static func string(_ v: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((v >> UInt32($0)) & 0xFF) }
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return "\(v)" }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func describe(_ status: OSStatus) -> String {
        let s = string(UInt32(bitPattern: status))
        return s == "\(UInt32(bitPattern: status))" ? "error \(status)" : "'\(s)'"
    }
}

/// Throws `SoniqueIOError.coreAudio` for a non-zero status.
@inline(__always)
func caCheck(_ status: OSStatus, _ what: @autoclosure () -> String) throws {
    guard status == noErr else { throw SoniqueIOError.coreAudio(what(), status) }
}

let ioLog = Logger(subsystem: "com.macloving.sonique", category: "IO")
let ioSignposter = OSSignposter(subsystem: "com.macloving.sonique", category: "IO")

extension AudioStreamBasicDescription {
    /// Native-endian Float32, non-interleaved (planar) PCM.
    static func planarFloat(sampleRate: Double, channels: Int) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
    }

    /// Interleaved packed PCM (integer or float), little-endian unless `bigEndian`.
    static func interleavedPCM(sampleRate: Double, channels: Int, bits: Int, float: Bool, bigEndian: Bool = false) -> AudioStreamBasicDescription {
        var flags: AudioFormatFlags = kAudioFormatFlagIsPacked
        flags |= float ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger
        if bigEndian { flags |= kAudioFormatFlagIsBigEndian }
        let bytes = UInt32(bits / 8 * channels)
        return AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: flags,
            mBytesPerPacket: bytes, mFramesPerPacket: 1, mBytesPerFrame: bytes,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: UInt32(bits), mReserved: 0)
    }

    /// A compressed format with the given ID; other fields are filled in by Core Audio.
    static func compressed(_ formatID: AudioFormatID, sampleRate: Double, channels: Int, flags: AudioFormatFlags = 0, framesPerPacket: UInt32 = 0) -> AudioStreamBasicDescription {
        var d = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: formatID, mFormatFlags: flags,
            mBytesPerPacket: 0, mFramesPerPacket: framesPerPacket, mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        _ = AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, nil, &size, &d)
        return d
    }
}

/// Runtime discovery of Core Audio codecs.
enum CodecAvailability {
    private static func formats(_ property: AudioFormatPropertyID) -> Set<AudioFormatID> {
        var size: UInt32 = 0
        guard AudioFormatGetPropertyInfo(property, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioFormatID](repeating: 0, count: Int(size) / MemoryLayout<AudioFormatID>.size)
        let status = ids.withUnsafeMutableBytes { AudioFormatGetProperty(property, 0, nil, &size, $0.baseAddress) }
        return status == noErr ? Set(ids) : []
    }

    static let encoders: Set<AudioFormatID> = formats(kAudioFormatProperty_EncodeFormatIDs)
    static let decoders: Set<AudioFormatID> = formats(kAudioFormatProperty_DecodeFormatIDs)

    static func canEncode(_ id: AudioFormatID) -> Bool { encoders.contains(id) }
    static func canDecode(_ id: AudioFormatID) -> Bool { decoders.contains(id) }
}

/// Human-readable name of a Core Audio format ID ("AAC", "Apple Lossless", …).
func codecDisplayName(_ asbd: AudioStreamBasicDescription) -> String {
    switch asbd.mFormatID {
    case kAudioFormatLinearPCM: return (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0 ? "Linear PCM (float)" : "Linear PCM"
    case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD: return "AAC"
    case kAudioFormatAppleLossless: return "Apple Lossless"
    case kAudioFormatFLAC: return "FLAC"
    case kAudioFormatMPEGLayer3: return "MP3"
    case kAudioFormatMPEGLayer2: return "MP2"
    case kAudioFormatOpus: return "Opus"
    case kAudioFormatAC3: return "AC-3"
    case kAudioFormatEnhancedAC3: return "E-AC-3"
    case kAudioFormatAMR: return "AMR"
    case kAudioFormatAMR_WB: return "AMR-WB"
    case kAudioFormatULaw: return "µ-law"
    case kAudioFormatALaw: return "A-law"
    case kAudioFormatAppleIMA4: return "IMA 4:1"
    default: return FourCC.string(asbd.mFormatID)
    }
}

/// Whether a Core Audio format is lossless.
func isLosslessFormat(_ id: AudioFormatID) -> Bool {
    [kAudioFormatLinearPCM, kAudioFormatAppleLossless, kAudioFormatFLAC].contains(id)
}
