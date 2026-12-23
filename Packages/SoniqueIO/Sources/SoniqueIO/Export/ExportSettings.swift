import AudioToolbox
import Foundation

/// Export file formats.
public enum ExportFormat: String, CaseIterable, Codable, Sendable {
    case wav, aiff, caf, flac, alac, aac, mp3, opus, ogg, amr

    /// File name extension written for this format.
    public var fileExtension: String {
        switch self {
        case .wav: "wav"
        case .aiff: "aiff"
        case .caf: "caf"
        case .flac: "flac"
        case .alac, .aac: "m4a"
        case .mp3: "mp3"
        case .opus: "opus"
        case .ogg: "ogg"
        case .amr: "amr"
        }
    }

    /// Name shown in the export sheet.
    public var displayName: String {
        switch self {
        case .wav: "WAV"
        case .aiff: "AIFF"
        case .caf: "Core Audio Format (CAF)"
        case .flac: "FLAC"
        case .alac: "Apple Lossless (ALAC)"
        case .aac: "AAC (M4A)"
        case .mp3: "MP3"
        case .opus: "Opus"
        case .ogg: "Ogg Vorbis"
        case .amr: "AMR-NB"
        }
    }

    /// Whether this Mac can encode the format (Core Audio codecs are probed at runtime).
    public var isAvailable: Bool {
        switch self {
        case .wav, .aiff, .caf, .mp3, .ogg: true
        case .flac: CodecAvailability.canEncode(kAudioFormatFLAC)
        case .alac: CodecAvailability.canEncode(kAudioFormatAppleLossless)
        case .aac: CodecAvailability.canEncode(kAudioFormatMPEG4AAC)
        case .opus: CodecAvailability.canEncode(kAudioFormatOpus)
        case .amr: CodecAvailability.canEncode(kAudioFormatAMR)
        }
    }

    /// Whether the format preserves samples exactly (after bit-depth reduction).
    public var isLossless: Bool { [.wav, .aiff, .caf, .flac, .alac].contains(self) }
    /// Whether tags from the Metadata Editor are written.
    public var supportsMetadata: Bool { self != .amr }
    /// Whether label-derived chapters are written (MP4 chapter track, ID3 CHAP/CTOC, Vorbis CHAPTERxxx).
    public var supportsChapters: Bool { [.mp3, .aac, .alac, .flac, .ogg, .opus].contains(self) }
    /// Whether cover artwork is embedded.
    public var supportsArtwork: Bool { [.wav, .aiff, .flac, .alac, .aac, .mp3, .ogg, .opus].contains(self) }

    /// Sample rates the encoder accepts (empty = any).
    public var supportedSampleRates: [Double] {
        switch self {
        case .mp3: [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000]
        case .opus: [48000]
        case .amr: [8000]
        case .aac: [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000]
        default: []
        }
    }

    /// Maximum channel count the encoder supports.
    public var maxChannels: Int {
        switch self {
        case .mp3, .opus: 2
        case .amr: 1
        default: 8
        }
    }
}

/// Dither applied when reducing to integer sample formats.
public enum DitherType: String, CaseIterable, Codable, Sendable {
    case none, rectangle, triangle, shaped
}

/// Everything that controls an export.
public struct ExportSettings: Codable, Sendable, Hashable {
    public enum PCMFormat: String, CaseIterable, Codable, Sendable {
        case int16, int24, int32, float32

        public var bitDepth: Int {
            switch self {
            case .int16: 16
            case .int24: 24
            case .int32, .float32: 32
            }
        }

        public var isFloat: Bool { self == .float32 }
    }

    public enum AACMode: String, CaseIterable, Codable, Sendable { case cbr, vbr }
    public enum MP3Mode: String, CaseIterable, Codable, Sendable { case cbr, abr, vbr }
    public enum MP3ChannelMode: String, CaseIterable, Codable, Sendable { case joint, stereo, mono }
    public enum OpusApplication: String, CaseIterable, Codable, Sendable { case voip, audio, lowdelay }

    public var format: ExportFormat
    public var sampleRate: Double
    public var channelCount: Int
    /// Optional custom mapping: `channelMapping[out][in]` is the gain from input channel `in` to output `out`.
    public var channelMapping: [[Double]]?
    public var pcmFormat: PCMFormat
    /// FLAC compression level 0–8.
    public var flacLevel: Int
    /// FLAC bit depth, 16 or 24.
    public var flacBitDepth: Int
    /// ALAC bit depth, 16 or 24.
    public var alacBitDepth: Int
    public var aacMode: AACMode
    /// AAC bit rate in kbit/s (CBR).
    public var aacBitrate: Int
    /// AAC VBR quality 0–127 (Core Audio `kAudioCodecPropertySoundQualityForVBR`).
    public var aacVBRQuality: Int
    public var mp3Mode: MP3Mode
    /// MP3 bit rate in kbit/s (CBR/ABR).
    public var mp3Bitrate: Int
    /// LAME VBR quality 0 (best) – 9.
    public var mp3VBRQuality: Int
    public var mp3ChannelMode: MP3ChannelMode
    /// Opus bit rate in kbit/s.
    public var opusBitrate: Int
    public var opusVBR: Bool
    public var opusApplication: OpusApplication
    /// Vorbis quality 0–10.
    public var vorbisQuality: Double
    public var dither: DitherType
    public var highQualityResampling: Bool

    /// Settings with general defaults; prefer `defaults(for:)` for per-format defaults.
    public init(format: ExportFormat, sampleRate: Double = 48_000, channelCount: Int = 2) {
        self.format = format
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        channelMapping = nil
        pcmFormat = .int24
        flacLevel = 5
        flacBitDepth = 24
        alacBitDepth = 24
        aacMode = .vbr
        aacBitrate = 256
        aacVBRQuality = 110
        mp3Mode = .vbr
        mp3Bitrate = 192
        mp3VBRQuality = 2
        mp3ChannelMode = .joint
        opusBitrate = 128
        opusVBR = true
        opusApplication = .audio
        vorbisQuality = 6
        dither = .shaped
        highQualityResampling = true
    }

    /// Sensible defaults per format.
    public static func defaults(for format: ExportFormat) -> ExportSettings {
        var s = ExportSettings(format: format)
        switch format {
        case .wav, .aiff, .caf: s.pcmFormat = .int24
        case .flac, .alac: s.sampleRate = 48_000
        case .aac: s.sampleRate = 48_000
        case .mp3: s.sampleRate = 44_100
        case .opus: s.sampleRate = 48_000
        case .ogg: s.sampleRate = 48_000
        case .amr:
            s.sampleRate = 8000
            s.channelCount = 1
        }
        return s
    }

    /// Integer bit depth the encoder receives (nil for float/lossy paths where no dither applies).
    var integerBitDepth: Int? {
        switch format {
        case .wav, .aiff, .caf: pcmFormat.isFloat ? nil : pcmFormat.bitDepth
        case .flac: flacBitDepth == 16 ? 16 : 24
        case .alac: alacBitDepth == 16 ? 16 : 24
        case .amr: 16
        default: nil
        }
    }
}
