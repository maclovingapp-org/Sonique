import Foundation
import SoniqueCore

/// Module marker for SoniqueIO.
public enum SoniqueIOModule {
    public static let name = "SoniqueIO"
}

/// A chapter (from labels on export, or read from M4A/M4B/MP3/Ogg files on import). Times in seconds.
public struct ChapterMark: Codable, Sendable, Hashable {
    public var start: Double
    public var end: Double
    public var title: String

    public init(start: Double, end: Double, title: String) {
        self.start = start
        self.end = max(end, start)
        self.title = title
    }

    /// Chapters from labels: region labels keep their end; point labels run to the next label (or `duration`).
    public static func fromLabels(_ labels: [Label], duration: Double) -> [ChapterMark] {
        let sorted = labels.sorted { $0.start < $1.start }
        return sorted.enumerated().map { i, l in
            let next = i + 1 < sorted.count ? sorted[i + 1].start : max(duration, l.end)
            return ChapterMark(start: l.start, end: l.isPoint ? next : l.end, title: l.text)
        }
    }
}

/// Everything known about an audio file without decoding it.
public struct AudioFileInfo: Sendable, Hashable {
    public var url: URL
    /// Container name, e.g. "WAVE", "MPEG-4 Audio", "Ogg".
    public var formatName: String
    /// Codec name, e.g. "Linear PCM", "AAC", "Vorbis".
    public var codecName: String
    public var sampleRate: Double
    public var channelCount: Int
    public var frameCount: Int64
    public var duration: Double
    /// Source bit depth for PCM / lossless codecs.
    public var bitDepth: Int?
    /// Average bit rate in bits per second for compressed codecs.
    public var bitRate: Int?
    public var isLossless: Bool
    public var hasVideo: Bool
    public var metadata: ProjectMetadata
    public var chapters: [ChapterMark]

    public init(url: URL, formatName: String, codecName: String, sampleRate: Double, channelCount: Int, frameCount: Int64,
                bitDepth: Int? = nil, bitRate: Int? = nil, isLossless: Bool, hasVideo: Bool = false,
                metadata: ProjectMetadata = ProjectMetadata(), chapters: [ChapterMark] = []) {
        self.url = url
        self.formatName = formatName
        self.codecName = codecName
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.frameCount = frameCount
        duration = sampleRate > 0 ? Double(frameCount) / sampleRate : 0
        self.bitDepth = bitDepth
        self.bitRate = bitRate
        self.isLossless = isLossless
        self.hasVideo = hasVideo
        self.metadata = metadata
        self.chapters = chapters
    }
}

/// Progress of a streaming import. `partialChannels` holds the blocks flushed so far (progressive waveform).
public struct ImportProgress: Sendable {
    public var fraction: Double
    public var partialChannels: [SampleSequence]

    public init(fraction: Double, partialChannels: [SampleSequence]) {
        self.fraction = fraction
        self.partialChannels = partialChannels
    }
}

/// Decoded audio stored in a `BlockStore`, one sequence per channel.
public struct ImportedAudio: Sendable {
    public var channels: [SampleSequence]
    public var sampleRate: Double
    public var info: AudioFileInfo

    public init(channels: [SampleSequence], sampleRate: Double, info: AudioFileInfo) {
        self.channels = channels
        self.sampleRate = sampleRate
        self.info = info
    }

    public var frameCount: Int64 { channels.first?.length ?? 0 }
}

/// Errors thrown by SoniqueIO.
public enum SoniqueIOError: Error, LocalizedError, Equatable {
    case unsupportedFormat(String)
    case unreadable(String)
    case corrupt(String)
    case coreAudio(String, OSStatus)
    case encoderUnavailable(String)
    case writeFailed(String)
    case invalidSettings(String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedFormat(what): "Unsupported format: \(what)."
        case let .unreadable(what): "The file could not be read: \(what)."
        case let .corrupt(what): "The file is damaged: \(what)."
        case let .coreAudio(what, status): "\(what) failed (\(FourCC.describe(status)))."
        case let .encoderUnavailable(what): "No \(what) encoder is available on this Mac."
        case let .writeFailed(what): "The file could not be written: \(what)."
        case let .invalidSettings(what): "Invalid export settings: \(what)."
        }
    }
}
