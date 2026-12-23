import Accelerate
import Foundation
import SoniqueCore
import SoniqueDSP

/// Streaming export writer. Accepts planar Float32 at `inputSampleRate`; handles channel mapping
/// (downmix/upmix/custom matrix), sample-rate conversion, dither and the format's encoder.
/// Call `finish()` to complete the file; a writer released without finishing removes its partial file.
public final class AudioFileWriter {
    public let url: URL
    public let settings: ExportSettings
    public let inputSampleRate: Double
    public let inputChannelCount: Int
    /// Actual output rate and channel count (clamped to what the format supports).
    public let outputSampleRate: Double
    public let outputChannelCount: Int
    private let matrix: [[Float]]
    private let backend: any EncoderBackend
    private let stagingDirectory: URL
    private let stagingURL: URL
    private let resampler: SampleRateConverter?
    private var mixed: [[Float]]
    private var state: State = .open
    private let signpost: OSSignpostIntervalState

    private enum State { case open, finished, cancelled }

    /// Creates the file and encoder. Metadata and chapters are ignored by formats that cannot carry them.
    /// Throws `SoniqueIOError.encoderUnavailable` when the format cannot be encoded on this Mac.
    public init(url: URL, settings: ExportSettings, inputSampleRate: Double, inputChannelCount: Int,
                metadata: ProjectMetadata, chapters: [ChapterMark]) throws {
        guard inputChannelCount > 0, inputSampleRate > 0 else { throw SoniqueIOError.invalidSettings("empty input") }
        guard settings.format.isAvailable else { throw SoniqueIOError.encoderUnavailable(settings.format.displayName) }
        self.url = url
        self.settings = settings
        self.inputSampleRate = inputSampleRate
        self.inputChannelCount = inputChannelCount
        let rate = AudioFileWriter.outputRate(settings)
        outputSampleRate = rate
        let m = AudioFileWriter.mixMatrix(settings, inputChannels: inputChannelCount)
        matrix = m
        let channels = m.count
        outputChannelCount = channels
        mixed = [[Float]](repeating: [], count: channels)
        resampler = abs(rate - inputSampleRate) > 1e-6
            ? try SampleRateConverter(channels: channels, inputRate: inputSampleRate, outputRate: rate, highQuality: settings.highQualityResampling)
            : nil
        let meta = settings.format.supportsMetadata ? metadata : ProjectMetadata()
        let marks = settings.format.supportsChapters ? chapters : []
        // Keep the previous destination intact until the new audio is finalized successfully.
        let fm = FileManager.default
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        stagingDirectory = staging
        let work = staging.appending(path: url.lastPathComponent)
        stagingURL = work
        var initialized = false
        defer { if !initialized { try? fm.removeItem(at: staging) } }
        switch settings.format {
        case .wav, .aiff:
            backend = try PCMContainerEncoder(url: work, container: settings.format == .wav ? .wav : .aiff, channels: channels, sampleRate: rate,
                                              format: settings.pcmFormat, dither: settings.dither, metadata: meta, chapters: marks)
        case .caf, .flac, .alac, .aac, .amr:
            backend = try CoreAudioEncoder(url: work, settings: settings, channels: channels, sampleRate: rate, metadata: meta, chapters: marks)
        case .mp3:
            backend = try LameEncoder(url: work, settings: settings, channels: channels, sampleRate: rate, metadata: meta, chapters: marks)
        case .ogg:
            backend = try VorbisEncoder(url: work, settings: settings, channels: channels, sampleRate: rate, metadata: meta, chapters: marks)
        case .opus:
            backend = try OpusEncoder(url: work, settings: settings, channels: channels, metadata: meta, chapters: marks)
        }
        initialized = true
        signpost = ioSignposter.beginInterval("Export", "\(settings.format.rawValue)")
    }

    deinit {
        if state == .open { backend.abort() }
        try? FileManager.default.removeItem(at: stagingDirectory)
    }

    /// Nearest sample rate the format accepts.
    static func outputRate(_ s: ExportSettings) -> Double {
        let allowed = s.format.supportedSampleRates
        guard !allowed.isEmpty, !allowed.contains(s.sampleRate) else { return s.sampleRate }
        return allowed.min { abs($0 - s.sampleRate) < abs($1 - s.sampleRate) } ?? s.sampleRate
    }

    /// `matrix[out][in]` gains: custom mapping, or default down/up-mix to the requested channel count.
    static func mixMatrix(_ s: ExportSettings, inputChannels n: Int) -> [[Float]] {
        if let custom = s.channelMapping, !custom.isEmpty {
            return custom.prefix(s.format.maxChannels).map { row in (0..<n).map { $0 < row.count ? Float(row[$0]) : 0 } }
        }
        var out = min(max(s.channelCount, 1), s.format.maxChannels)
        if s.format == .mp3, s.mp3ChannelMode == .mono { out = 1 }
        var m = [[Float]](repeating: [Float](repeating: 0, count: n), count: out)
        if out == n {
            for i in 0..<n { m[i][i] = 1 }
        } else if out == 1 {
            for i in 0..<n where !(n == 6 && i == 3) { m[0][i] = 1 / Float(n == 6 ? 5 : n) }
        } else if n == 1 {
            for o in 0..<min(out, 2) { m[o][0] = 1 }
        } else if out == 2 && n == 6 {
            // ITU 5.1 → stereo (WAV order L R C LFE Ls Rs), LFE dropped.
            let g: Float = 0.7071
            m[0] = [1, 0, g, 0, g, 0].map { $0 / (1 + 2 * g) }
            m[1] = [0, 1, g, 0, 0, g].map { $0 / (1 + 2 * g) }
        } else if out == 2 {
            let perSide = Float((n + 1) / 2)
            for i in 0..<n { m[i % 2][i] = 1 / perSide }
        } else {
            for i in 0..<min(n, out) { m[i][i] = 1 }
        }
        return m
    }

    /// Appends `frameCount` frames of planar audio at `inputSampleRate`.
    public func write(_ channels: [UnsafeBufferPointer<Float>], frameCount: Int) throws {
        guard state == .open else { throw SoniqueIOError.writeFailed("writer is closed") }
        guard frameCount > 0 else { return }
        guard channels.count >= inputChannelCount, channels.allSatisfy({ $0.count >= frameCount }) else {
            throw SoniqueIOError.invalidSettings("expected \(inputChannelCount) channels of \(frameCount) frames")
        }
        for o in 0..<outputChannelCount {
            if mixed[o].count < frameCount { mixed[o] = [Float](repeating: 0, count: frameCount) }
            let row = matrix[o]
            mixed[o].withUnsafeMutableBufferPointer { dst in
                vDSP_vclr(dst.base, 1, vDSP_Length(frameCount))
                for (i, gain) in row.enumerated() where gain != 0 {
                    if gain == 1 {
                        vDSP_vadd(dst.base, 1, channels[i].base, 1, dst.base, 1, vDSP_Length(frameCount))
                    } else {
                        var g = gain
                        vDSP_vsma(channels[i].base, 1, &g, dst.base, 1, dst.base, 1, vDSP_Length(frameCount))
                    }
                }
            }
        }
        try withPointers(mixed) { pointers in
            if let resampler {
                try resampler.process(pointers, frames: frameCount) { out, n in try backend.encode(out.map(\.base), frames: n) }
            } else {
                try backend.encode(pointers, frames: frameCount)
            }
        }
    }

    /// Flushes the resampler and encoder and closes the file.
    public func finish() throws {
        guard state == .open else { return }
        do {
            if let resampler {
                try resampler.finish { out, n in try backend.encode(out.map(\.base), frames: n) }
            }
            try backend.finish()
            try Task.checkCancellation()
            let fm = FileManager.default
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: stagingURL)
            } else {
                try fm.moveItem(at: stagingURL, to: url)
            }
            try? fm.removeItem(at: stagingDirectory)
            state = .finished
            ioSignposter.endInterval("Export", signpost)
        } catch {
            cancel()
            throw error
        }
    }

    /// Stops writing and removes the partial file.
    public func cancel() {
        guard state == .open else { return }
        state = .cancelled
        backend.abort()
        try? FileManager.default.removeItem(at: stagingDirectory)
        ioSignposter.endInterval("Export", signpost)
    }
}
