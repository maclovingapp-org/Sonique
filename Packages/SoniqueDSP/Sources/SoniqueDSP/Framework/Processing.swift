import Foundation

/// Format of the audio an offline processor will receive.
public struct AudioFormatInfo: Sendable, Hashable {
    public var sampleRate: Double
    public var channelCount: Int
    /// Total frames the host will feed (for generators: frames to generate).
    public var totalFrames: Int64

    public init(sampleRate: Double, channelCount: Int, totalFrames: Int64) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.totalFrames = totalFrames
    }
}

/// Reads a mono side-chain signal (Auto Duck control track) aligned to the processed region.
public protocol SidechainReader: Sendable {
    /// Fills `buffer` with the control signal starting at `frame` (relative to the region start).
    func read(frame: Int64, into buffer: UnsafeMutableBufferPointer<Float>)
}

/// Spectral noise fingerprint captured by "Get Noise Profile".
public struct NoiseProfile: Sendable, Codable, Hashable {
    public var sampleRate: Double
    public var fftSize: Int
    /// Mean power per FFT bin (fftSize/2 + 1 values).
    public var meanPower: [Float]
    /// Per-bin power that noise rarely exceeds (used as a gating threshold).
    public var peakPower: [Float]
    public var frameCount: Int

    public init(sampleRate: Double, fftSize: Int, meanPower: [Float], peakPower: [Float], frameCount: Int) {
        self.sampleRate = sampleRate
        self.fftSize = fftSize
        self.meanPower = meanPower
        self.peakPower = peakPower
        self.frameCount = frameCount
    }
}

/// Extra information an effect may need beyond the audio.
public struct EffectContext: Sendable {
    /// Selection start on the project timeline, seconds.
    public var selectionStart: Double
    /// Spectral selection (Hz) for spectral tools.
    public var spectralRange: ClosedRange<Double>?
    public var noiseProfile: NoiseProfile?
    public var sidechain: (any SidechainReader)?
    public var tempo: Double
    public var isPreview: Bool
    /// Shared range for an envelope split across several clips.
    public var selectionFrameCount: Int64? = nil
    public var selectionFrameOffset: Int64 = 0

    public init(selectionStart: Double = 0, spectralRange: ClosedRange<Double>? = nil, noiseProfile: NoiseProfile? = nil, sidechain: (any SidechainReader)? = nil, tempo: Double = 120, isPreview: Bool = false) {
        self.selectionStart = selectionStart
        self.spectralRange = spectralRange
        self.noiseProfile = noiseProfile
        self.sidechain = sidechain
        self.tempo = tempo
        self.isPreview = isPreview
    }
}

/// A window of planar input audio handed to an offline processor.
public struct AudioChunk {
    public let channels: [UnsafeBufferPointer<Float>]
    public let frameCount: Int
    /// Offset of the first frame relative to the start of the processed region.
    public let startFrame: Int64

    public init(channels: [UnsafeBufferPointer<Float>], frameCount: Int, startFrame: Int64) {
        self.channels = channels
        self.frameCount = frameCount
        self.startFrame = startFrame
    }
}

/// Growable planar output buffer. The host drains it into sample blocks as it fills.
public struct AudioOutput {
    public private(set) var channels: [[Float]]

    public init(channelCount: Int, reservingCapacity: Int = 0) {
        channels = (0..<channelCount).map { _ in
            var a = [Float]()
            a.reserveCapacity(reservingCapacity)
            return a
        }
    }

    public var channelCount: Int { channels.count }

    /// Frames available in every channel.
    public var frameCount: Int { channels.map(\.count).min() ?? 0 }

    public mutating func append(channel: Int, _ samples: UnsafeBufferPointer<Float>) {
        channels[channel].append(contentsOf: samples)
    }

    public mutating func append(channel: Int, _ samples: [Float]) {
        channels[channel].append(contentsOf: samples)
    }

    /// Appends the chunk unchanged (bypass).
    public mutating func append(_ chunk: AudioChunk) {
        for c in 0..<min(channelCount, chunk.channels.count) {
            channels[c].append(contentsOf: chunk.channels[c])
        }
    }

    /// Appends `count` frames per channel and lets `body` fill them in place.
    public mutating func appendFrames(count: Int, _ body: (_ channel: Int, _ buffer: UnsafeMutableBufferPointer<Float>) -> Void) {
        for c in 0..<channelCount {
            let old = channels[c].count
            channels[c].append(contentsOf: repeatElement(0, count: count))
            channels[c].withUnsafeMutableBufferPointer { buf in
                body(c, UnsafeMutableBufferPointer(rebasing: buf[old..<(old + count)]))
            }
        }
    }

    /// Removes and returns the first `count` frames of every channel (or all when nil).
    public mutating func drain(upTo count: Int? = nil) -> [[Float]] {
        let n = min(count ?? frameCount, frameCount)
        var out = [[Float]]()
        out.reserveCapacity(channelCount)
        for c in 0..<channelCount {
            out.append(Array(channels[c].prefix(n)))
            channels[c].removeFirst(n)
        }
        return out
    }
}

/// A time-stamped marker produced by analyzers (Beat Finder, Label Sounds, Find Clipping…).
public struct AnalysisLabel: Sendable, Hashable, Codable {
    /// Seconds relative to the analyzed region start.
    public var start: Double
    public var end: Double
    public var text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// Result of an analyzer run, shown in a glass report sheet.
public struct AnalysisReport: Sendable {
    public struct Line: Sendable, Hashable {
        public var label: String
        public var value: String
        public init(_ label: String, _ value: String) {
            self.label = label
            self.value = value
        }
    }

    public var title: String
    public var lines: [Line]
    public var labels: [AnalysisLabel]
    public var plot: ResponseCurve?
    /// Pass/fail verdict (Contrast).
    public var passed: Bool?
    /// Plain-text export (Plot Spectrum "Export…", Sample Data Export).
    public var exportText: String?

    public init(title: String, lines: [Line] = [], labels: [AnalysisLabel] = [], plot: ResponseCurve? = nil, passed: Bool? = nil, exportText: String? = nil) {
        self.title = title
        self.lines = lines
        self.labels = labels
        self.plot = plot
        self.passed = passed
        self.exportText = exportText
    }
}

/// Offline (render-to-new-blocks) processing contract.
///
/// The host calls `prepare`, then (if `needsAnalysisPass`) `analyze` over every chunk,
/// then `process` over every chunk in order, then `finish`. Output may be longer or
/// shorter than input when the descriptor's `changesLength` is true.
public protocol OfflineProcessor: AnyObject {
    var needsAnalysisPass: Bool { get }
    /// Output channel count when it differs from input (nil = same).
    var outputChannelCount: Int? { get }
    func prepare(format: AudioFormatInfo, context: EffectContext) throws
    func analyze(_ chunk: AudioChunk) throws
    func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws
    func finish(into output: inout AudioOutput) throws
    /// Analyzers return their findings here after `finish`.
    func report() -> AnalysisReport?
}

extension OfflineProcessor {
    public var needsAnalysisPass: Bool { false }
    public var outputChannelCount: Int? { nil }
    public func analyze(_ chunk: AudioChunk) throws {}
    public func finish(into output: inout AudioOutput) throws {}
    public func report() -> AnalysisReport? { nil }
}

/// Real-time processing contract used by track/master effect racks.
///
/// `process` runs on the Core Audio I/O thread: it must not allocate, lock, log,
/// or touch reference-counted objects. Parameter updates arrive through
/// `setParameters` on another thread and must be published with atomics.
public protocol RealtimeProcessor: AnyObject, Sendable {
    func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int)
    func setParameters(_ parameters: EffectParameters)
    /// Clears delay lines/state. Called off the audio thread while the processor is not running.
    func reset()
    func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int)
    var latencyFrames: Int { get }
    /// Frames of ring-out after input stops (reverb/delay), used when rendering offline.
    var tailFrames: Int { get }
}

extension RealtimeProcessor {
    public var latencyFrames: Int { 0 }
    public var tailFrames: Int { 0 }
}
