import Foundation
import os
import SoniqueCore
import SoniqueDSP

/// Reads a track's audio on the project timeline (topmost clip wins, gaps are silence,
/// raw samples without gain — what analyzers and side-chains see). Thread-safe.
public struct TrackTimelineReader: Sendable {
    public let clips: [Clip]
    public let store: BlockStore
    public let sampleRate: Double
    public let channelCount: Int

    /// - Parameter clips: project-rate, unstretched clips (use `Clip.flattened`).
    public init(clips: [Clip], store: BlockStore, sampleRate: Double, channelCount: Int) {
        self.clips = clips
        self.store = store
        self.sampleRate = sampleRate
        self.channelCount = channelCount
    }

    /// Fills `out` with `count` frames of `channel` starting at timeline frame `frame`.
    public func read(channel: Int, frame: Int64, count: Int, into out: UnsafeMutablePointer<Float>) throws {
        out.update(repeating: 0, count: count)
        let end = frame + Int64(count)
        for c in clips {
            let c0 = Int64((c.start * sampleRate).rounded())
            let c1 = c0 + c.visibleSourceLength
            let a = max(frame, c0), b = min(end, c1)
            guard b > a else { continue }
            let seq = c.channels[min(channel, c.channels.count - 1)]
            try SequenceReader(store: store, sequence: seq).read(from: c.trimStart + (a - c0), count: Int(b - a), into: out + Int(a - frame))
        }
    }

    /// Mono mix of all channels.
    public func readMono(frame: Int64, count: Int, into out: UnsafeMutablePointer<Float>) throws {
        try read(channel: 0, frame: frame, count: count, into: out)
        guard channelCount > 1 else { return }
        var tmp = [Float](repeating: 0, count: count)
        for ch in 1..<channelCount {
            try tmp.withMutableBase { try read(channel: ch, frame: frame, count: count, into: $0) }
            tmp.withBase { VectorOps.mixAdd($0, into: out, count) }
        }
        VectorOps.scale(out, count, by: 1 / Float(channelCount))
    }
}

/// Auto Duck control signal backed by a track.
struct TrackSidechain: SidechainReader {
    let reader: TrackTimelineReader
    let regionStartFrame: Int64

    func read(frame: Int64, into buffer: UnsafeMutableBufferPointer<Float>) {
        try? reader.readMono(frame: regionStartFrame + frame, count: buffer.count, into: buffer.base)
    }
}

/// Where processor input comes from.
public enum ProcessingSource: Sendable {
    /// Clip source sequences starting at a source sample index.
    case sequences([SampleSequence], start: Int64)
    /// A track's timeline audio starting at a project frame.
    case timeline(TrackTimelineReader, startFrame: Int64)
    /// Digital silence (generators).
    case silence(channels: Int)

    var channelCount: Int {
        switch self {
        case let .sequences(s, _): s.count
        case let .timeline(r, _): r.channelCount
        case let .silence(n): n
        }
    }
}

/// Runs offline processors over stored audio, streaming into new blocks.
public enum OfflineRenderer {
    static let chunkFrames = 65_536
    static let signposter = OSSignposter(subsystem: "com.macloving.sonique", category: "Effects")

    public struct Result: Sendable {
        public var sequences: [SampleSequence]
        public var report: AnalysisReport?
        public var frames: Int64
    }

    private static func fill(_ source: ProcessingSource, store: BlockStore, offset: Int64, count: Int, buffers: inout [[Float]]) throws {
        for ch in buffers.indices {
            try buffers[ch].withMutableBase { p in
                switch source {
                case let .sequences(seqs, start):
                    try SequenceReader(store: store, sequence: seqs[min(ch, seqs.count - 1)]).read(from: start + offset, count: count, into: p)
                case let .timeline(reader, startFrame):
                    try reader.read(channel: ch, frame: startFrame + offset, count: count, into: p)
                case .silence:
                    p.update(repeating: 0, count: count)
                }
            }
        }
    }

    /// Processes `frames` of `source` through `descriptor`, writing the output as new sequences.
    public static func run(
        descriptor: EffectDescriptor,
        parameters: EffectParameters,
        source: ProcessingSource,
        frames: Int64,
        sampleRate: Double,
        context: EffectContext,
        store: BlockStore,
        writeOutput: Bool = true,
        analysisSource: ProcessingSource? = nil,
        analysisFrames: Int64? = nil,
        progress: @Sendable (Double) -> Void
    ) throws -> Result {
        let state = signposter.beginInterval("Effect", "\(descriptor.id)")
        defer { signposter.endInterval("Effect", state) }
        let channels = max(source.channelCount, 1)
        let processor = descriptor.makeOffline(parameters)
        try processor.prepare(format: AudioFormatInfo(sampleRate: sampleRate, channelCount: channels, totalFrames: frames), context: context)
        var buffers = [[Float]](repeating: [Float](repeating: 0, count: chunkFrames), count: channels)
        let passes = processor.needsAnalysisPass ? 2.0 : 1.0

        func forEachChunk(pass: Double, analyzing: Bool = false, _ body: (AudioChunk) throws -> Void) throws {
            var pos: Int64 = 0
            let length = analyzing ? (analysisFrames ?? frames) : frames
            while pos < length {
                try Task.checkCancellation()
                let n = Int(min(Int64(chunkFrames), length - pos))
                try fill(analyzing ? (analysisSource ?? source) : source, store: store, offset: pos, count: n, buffers: &buffers)
                try withExtendedLifetime(buffers) {
                    let ptrs = buffers.map { b in b.withUnsafeBufferPointer { UnsafeBufferPointer(start: $0.base, count: n) } }
                    try body(AudioChunk(channels: ptrs, frameCount: n, startFrame: pos))
                }
                pos += Int64(n)
                progress((pass + Double(pos) / Double(max(length, 1))) / passes)
            }
        }

        if processor.needsAnalysisPass {
            try forEachChunk(pass: 0, analyzing: true) { try processor.analyze($0) }
        }
        if descriptor.kind == .analyzer {
            var sink = AudioOutput(channelCount: channels)
            try processor.finish(into: &sink)
            return Result(sequences: [], report: processor.report(), frames: 0)
        }
        let outChannels = processor.outputChannelCount ?? channels
        var output = AudioOutput(channelCount: outChannels, reservingCapacity: chunkFrames * 2)
        let writers = (0..<outChannels).map { _ in SequenceWriter(store: store) }
        var written: Int64 = 0
        func drain(all: Bool) throws {
            guard all || output.frameCount >= BlockStore.maxBlockSamples / 4 else { return }
            let data = output.drain()
            if writeOutput {
                for (i, ch) in data.enumerated() { try writers[i].append(ch) }
            }
            written += Int64(data.first?.count ?? 0)
        }
        try forEachChunk(pass: passes - 1) { chunk in
            try processor.process(chunk, into: &output)
            try drain(all: false)
        }
        try processor.finish(into: &output)
        try drain(all: true)
        let seqs = try writeOutput ? writers.map { try $0.finish() } : []
        return Result(sequences: seqs, report: processor.report(), frames: written)
    }

    /// Renders up to `maxFrames` of processed audio into memory (effect preview).
    public static func renderPreview(descriptor: EffectDescriptor, parameters: EffectParameters, source: ProcessingSource, frames: Int64, sampleRate: Double, context: EffectContext, store: BlockStore) throws -> [[Float]] {
        let channels = max(source.channelCount, 1)
        let processor = descriptor.makeOffline(parameters)
        var ctx = context
        ctx.isPreview = true
        try processor.prepare(format: AudioFormatInfo(sampleRate: sampleRate, channelCount: channels, totalFrames: frames), context: ctx)
        var buffers = [[Float]](repeating: [Float](repeating: 0, count: Int(frames)), count: channels)
        try fill(source, store: store, offset: 0, count: Int(frames), buffers: &buffers)
        let ptrs = buffers.map { b in b.withUnsafeBufferPointer { UnsafeBufferPointer(start: $0.base, count: Int(frames)) } }
        let chunk = AudioChunk(channels: ptrs, frameCount: Int(frames), startFrame: 0)
        if processor.needsAnalysisPass { try withExtendedLifetime(buffers) { try processor.analyze(chunk) } }
        var out = AudioOutput(channelCount: processor.outputChannelCount ?? channels)
        try withExtendedLifetime(buffers) { try processor.process(chunk, into: &out) }
        try processor.finish(into: &out)
        return out.channels
    }
}
