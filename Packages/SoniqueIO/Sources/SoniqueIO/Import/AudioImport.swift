import AudioToolbox
import Foundation
import SoniqueCore
import UniformTypeIdentifiers

/// Audio file import: probing, streaming decode into the block store, raw data import.
public enum AudioImport {
    /// File extensions the importer accepts (AC-3/E-AC-3/AMR only when Core Audio can decode them).
    public static var supportedFileExtensions: [String] {
        var exts = ["wav", "wave", "bwf", "rf64", "w64", "aif", "aiff", "aifc", "caf", "flac", "m4a", "m4b", "m4r", "mp4", "m4v",
                    "mov", "aac", "adts", "mp3", "mp2", "ogg", "oga", "opus", "snd", "au", "sd2"]
        if CodecAvailability.canDecode(kAudioFormatAC3) { exts.append("ac3") }
        if CodecAvailability.canDecode(kAudioFormatEnhancedAC3) { exts += ["ec3", "eac3"] }
        if CodecAvailability.canDecode(kAudioFormatAMR) { exts += ["amr", "3gp", "3g2"] }
        return exts
    }

    /// Uniform types for open panels and drag-and-drop.
    public static var supportedContentTypes: [UTType] {
        var types: [UTType] = [.wav, .aiff, .mp3, .mpeg4Audio, .mpeg4Movie, .quickTimeMovie]
        for ext in supportedFileExtensions {
            if let t = UTType(filenameExtension: ext), !types.contains(t) { types.append(t) }
        }
        return types
    }

    /// Reads format, length, metadata and chapters without decoding.
    public static func probe(_ url: URL) throws -> AudioFileInfo {
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw SoniqueIOError.unreadable(url.lastPathComponent) }
        let kind = FormatSniffer.sniff(url)
        var info: AudioFileInfo
        switch kind {
        case .oggVorbis:
            info = try VorbisFileSource(url: url).info(url: url)
        case .oggOpus:
            info = try OggOpusSource.probe(url)
        case .quickTime:
            guard let i = MP4Reader.probe(url) else { throw SoniqueIOError.unsupportedFormat(url.lastPathComponent) }
            info = i
        case .mp4:
            let movie = MP4Reader.probe(url)
            if var ca = ExtAudioFileSource.probe(url) {
                ca.hasVideo = movie?.hasVideo ?? false
                ca.metadata = movie?.metadata ?? ProjectMetadata()
                ca.chapters = movie?.chapters ?? []
                info = ca
            } else if let movie {
                info = movie
            } else {
                throw SoniqueIOError.unsupportedFormat(url.lastPathComponent)
            }
            return info
        default:
            guard let i = ExtAudioFileSource.probe(url) else {
                throw SoniqueIOError.unsupportedFormat(url.pathExtension.isEmpty ? url.lastPathComponent : url.pathExtension.uppercased())
            }
            info = i
            let (m, c) = MetadataIO.readAll(url)
            info.metadata = m
            info.chapters = c
        }
        if let last = info.chapters.indices.last, info.chapters[last].end <= info.chapters[last].start {
            info.chapters[last].end = max(info.duration, info.chapters[last].start)
        }
        return info
    }

    /// Streams into blocks; converts to `targetSampleRate` (nil = keep native) with `AudioConverter`
    /// mastering-quality SRC. Cancellable (Task cancellation), reports progress ≥ 10×/s.
    public static func importAudio(from url: URL, store: BlockStore, targetSampleRate: Double?,
                                   progress: @escaping @Sendable (ImportProgress) -> Void) async throws -> ImportedAudio {
        let info = try probe(url)
        let signpost = ioSignposter.beginInterval("Import", "\(url.lastPathComponent)")
        defer { ioSignposter.endInterval("Import", signpost) }
        let kind = FormatSniffer.sniff(url)
        let factory = SinkFactory(store: store, targetRate: targetSampleRate, progress: progress)
        let channels: [SampleSequence]
        var rate = targetSampleRate ?? info.sampleRate
        let useAsset = kind == .quickTime || (info.hasVideo && ExtAudioFileSource.probe(url) == nil)
        if useAsset {
            let cancel = CancellationFlag()
            let sink = try await AssetReaderSource.decode(url, cancel: cancel, makeSink: factory.make(cancel))
            channels = try sink.finish()
            rate = sink.outputRate
        } else {
            let result = try await BlockingWork.run { cancel -> ([SampleSequence], Double) in
                let sink: ImportSink
                switch kind {
                case .oggVorbis:
                    let source = try VorbisFileSource(url: url)
                    sink = try factory.make(cancel)(source.channels, source.sampleRate, source.totalFrames)
                    try source.decode(into: sink)
                case .oggOpus:
                    if ExtAudioFileSource.probe(url) != nil {
                        sink = try ExtAudioFileSource.decode(url, makeSink: factory.make(cancel))
                    } else {
                        sink = try OggOpusSource.decode(url, makeSink: factory.make(cancel))
                    }
                default:
                    sink = try ExtAudioFileSource.decode(url, makeSink: factory.make(cancel))
                }
                return (try sink.finish(), sink.outputRate)
            }
            channels = result.0
            rate = result.1
        }
        ioLog.info("Imported \(url.lastPathComponent, privacy: .public): \(channels.count) ch, \(channels.first?.length ?? 0) frames")
        return ImportedAudio(channels: channels, sampleRate: rate, info: info)
    }

    /// Imports headerless audio with explicit settings.
    public static func importRaw(from url: URL, settings: RawImportSettings, store: BlockStore) async throws -> ImportedAudio {
        try await BlockingWork.run { cancel in
            try RawImporter.importRaw(url, settings: settings, store: store, cancel: cancel)
        }
    }

    /// Heuristic guess of raw encoding, byte order and channels (like Audacity's RawAudioGuess).
    public static func guessRawSettings(for url: URL) -> RawImportSettings {
        RawImporter.guess(url)
    }
}

/// Creates `ImportSink`s for a decoder once it knows the channel count and rate.
struct SinkFactory: Sendable {
    let store: BlockStore
    let targetRate: Double?
    let progress: @Sendable (ImportProgress) -> Void

    func make(_ cancel: CancellationFlag) -> (Int, Double, Int64) throws -> ImportSink {
        { channels, rate, frames in
            try ImportSink(store: store, channels: channels, sourceRate: rate, targetRate: targetRate,
                           expectedFrames: frames, cancel: cancel, progress: progress)
        }
    }
}
