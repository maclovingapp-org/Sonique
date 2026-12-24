import Accelerate
import Foundation
import os
import SoniqueCore
import SoniqueDSP

/// What an offline mixdown renders.
public struct MixdownOptions: Sendable, Hashable {
    /// Timeline range; nil = from 0 to the end of the last clip.
    public var range: TimeRange?
    /// Tracks to include; nil = every audio track.
    public var trackIDs: Set<TrackID>?
    public var includeMasterEffects: Bool
    /// Internal track bounces are inserted before the master stage.
    public var includeMasterGain: Bool = true
    /// Full arrangements and track bounces retain decay; exact selections remain exact by default.
    public var includeEffectTails: Bool = false
    /// Apply the time track's speed envelope (when the project has one).
    public var applyTimeTrack: Bool
    /// 1 = mono fold-down (L+R)/2, 2 = stereo; more puts stereo in the first two channels.
    public var channelCount: Int
    /// Frames per chunk handed to the consumer.
    public var chunkFrames: Int
    public var soloMode: SoloMode
    /// Honour mute/solo (Export "selected tracks" usually passes `trackIDs` and false).
    public var respectMuteSolo: Bool

    public init(range: TimeRange? = nil, trackIDs: Set<TrackID>? = nil, includeMasterEffects: Bool = true, applyTimeTrack: Bool = true, channelCount: Int = 2, chunkFrames: Int = 65_536, soloMode: SoloMode = .additive, respectMuteSolo: Bool = true) {
        self.range = range
        self.trackIDs = trackIDs
        self.includeMasterEffects = includeMasterEffects
        self.applyTimeTrack = applyTimeTrack
        self.channelCount = max(1, channelCount)
        self.chunkFrames = max(256, chunkFrames)
        self.soloMode = soloMode
        self.respectMuteSolo = respectMuteSolo
    }
}

/// Offline mixdown for export and Mix and Render. Uses the same `RenderPipeline` and
/// `TimelineMixer` as the real-time callback, so a mixdown is bit-identical to what the
/// engine plays (render determinism). Effect processors are created fresh (the live ones
/// belong to the audio thread). Safe to use from any thread; one render at a time per instance.
public final class MixdownRenderer: @unchecked Sendable {
    public let options: MixdownOptions
    public let sampleRate: Double
    /// Timeline range actually rendered.
    public let range: TimeRange
    private let project: Project
    private let store: BlockStore
    private let factory: RealtimeEffectFactory
    private var preparedSnapshot: RenderSnapshot?
    private static let signposter = OSSignposter(subsystem: "com.macloving.sonique", category: "Mixdown")

    public init(project: Project, store: BlockStore, options: MixdownOptions = MixdownOptions(), effectFactory: @escaping RealtimeEffectFactory = RealtimeEffects.registryFactory) {
        var p = project
        if !options.includeMasterGain { p.masterGainDB = 0 }
        if !options.respectMuteSolo {
            for i in p.tracks.indices {
                p.tracks[i].isMuted = false
                p.tracks[i].isSoloed = false
            }
        }
        self.project = p
        self.store = store
        self.options = options
        factory = effectFactory
        sampleRate = project.sampleRate
        let audio = project.tracks.filter { $0.kind == .audio && (options.trackIDs?.contains($0.id) ?? true) }
        let end = audio.map(\.endTime).max() ?? 0
        range = options.range ?? TimeRange(0, end)
    }

    /// Output length in frames (time track applied when enabled).
    public var outputFrameCount: Int64 {
        if options.includeEffectTails && preparedSnapshot == nil { preparedSnapshot = makeSnapshot() }
        return frameCount(tailFrames: options.includeEffectTails ? (preparedSnapshot?.effectTailFrames ?? 0) : 0)
    }

    private func frameCount(tailFrames: Int) -> Int64 {
        let envelope = options.applyTimeTrack ? project.timeTrack?.timeEnvelope : nil
        let end = range.end + Double(tailFrames) / sampleRate
        let seconds = TimeTrackMap.outputDuration(from: range.start, to: end, envelope: envelope)
        if envelope == nil || seconds == end - range.start {
            return Int64((end * sampleRate).rounded()) - Int64((range.start * sampleRate).rounded())
        }
        return Int64((seconds * sampleRate).rounded())
    }

    private func makeSnapshot(project source: Project? = nil) -> RenderSnapshot {
        let builder = SnapshotBuilder(factory: factory)
        var snapOptions = SnapshotOptions()
        snapOptions.soloMode = options.soloMode
        snapOptions.trackFilter = options.trackIDs
        snapOptions.includeMasterEffects = options.includeMasterEffects
        snapOptions.monitoring = false
        let snapshot = builder.build(project: source ?? project, store: store, options: snapOptions)
        if !options.applyTimeTrack { snapshot.rt.pointee.hasTimeTrack = false }
        return snapshot
    }

    /// Renders the range and optional decay, calling `body` with consecutive planar chunks.
    public func render(_ body: ([[Float]]) throws -> Void) throws {
        let interval = MixdownRenderer.signposter.beginInterval("Mixdown")
        defer { MixdownRenderer.signposter.endInterval("Mixdown", interval) }
        // A user can export before the UI's debounced background render finishes. Never
        // fall back to raw source samples for resampled, stretched, pitched or masked clips.
        var ready = project
        var caches = [String: ClipRenderCache]()
        var changed = false
        for ti in ready.tracks.indices where options.trackIDs?.contains(ready.tracks[ti].id) ?? true {
            for ci in ready.tracks[ti].clips.indices {
                let clip = ready.tracks[ti].clips[ci]
                guard clip.needsRender(projectRate: sampleRate), !clip.hasValidCache(projectRate: sampleRate) else { continue }
                try Task.checkCancellation()
                let key = clip.renderKey(projectRate: sampleRate)
                let cache = try caches[key] ?? ClipRenderer.render(clip, projectRate: sampleRate, store: store)
                caches[key] = cache
                ready.tracks[ti].clips[ci].renderCache = cache
                changed = true
            }
        }
        let snapshot = changed ? makeSnapshot(project: ready) : (preparedSnapshot ?? makeSnapshot())
        preparedSnapshot = nil
        // Playback skips audio it can't read, but an export with a silent hole must fail instead.
        if let id = snapshot.unreadableBlock { throw BlockStoreError.missingBlock(id) }
        let tail = options.includeEffectTails ? snapshot.effectTailFrames : 0
        let pipeline = RenderPipeline(sampleRate: sampleRate, maxFrames: TimelineMixer.defaultMaxFrames)
        let latency = snapshot.totalLatency
        let start = Int64((range.start * sampleRate).rounded())
        let end = Int64((range.end * sampleRate).rounded()) + Int64(tail)
        var transport = TransportRT()
        transport.start(PlayPlan([PlaySegment(start: start, end: end + Int64(latency))], loop: false, stopAtProjectEnd: false))
        var ctx = MixContext()
        ctx.meter = false
        let stereo = PlanarBuffer(channels: 2, capacity: TimelineMixer.defaultMaxFrames)
        let total = frameCount(tailFrames: tail)
        let speedAtStart = snapshot.rt.pointee.timeTrackSpeed(at: Double(start))
        var toDrop = Int64((Double(latency) / speedAtStart).rounded())
        var emitted: Int64 = 0
        var chunk = [[Float]](repeating: [], count: options.channelCount)
        for c in chunk.indices { chunk[c].reserveCapacity(options.chunkFrames) }
        while emitted < total {
            try Task.checkCancellation()
            let n = TimelineMixer.defaultMaxFrames
            _ = pipeline.render(snapshot.rt, transport: &transport, frames: n, into: UnsafePointer(stereo.pointers), context: &ctx)
            var offset = 0
            if toDrop > 0 {
                offset = Int(min(toDrop, Int64(n)))
                toDrop -= Int64(offset)
            }
            var remaining = min(Int64(n - offset), total - emitted)
            while remaining > 0 {
                let take = min(Int(remaining), options.chunkFrames - chunk[0].count)
                append(stereo, from: offset, count: take, to: &chunk)
                offset += take
                remaining -= Int64(take)
                emitted += Int64(take)
                if chunk[0].count == options.chunkFrames {
                    try body(chunk)
                    for c in chunk.indices { chunk[c].removeAll(keepingCapacity: true) }
                }
            }
        }
        if !chunk[0].isEmpty { try body(chunk) }
        withExtendedLifetime(snapshot) {}
    }

    /// Renders everything into memory (short ranges, tests).
    public func renderAll() throws -> [[Float]] {
        var out = [[Float]](repeating: [], count: options.channelCount)
        try render { chunk in
            for c in chunk.indices { out[c].append(contentsOf: chunk[c]) }
        }
        return out
    }

    /// Renders straight into new sample blocks ("Mix and Render"), one sequence per channel.
    public func renderToSequences(in blockStore: BlockStore) throws -> [SampleSequence] {
        let writers = (0..<options.channelCount).map { _ in SequenceWriter(store: blockStore) }
        try render { chunk in
            for c in chunk.indices { try writers[c].append(chunk[c]) }
        }
        return try writers.map { try $0.finish() }
    }

    /// Streams chunks asynchronously (export pipelines).
    public func chunks() -> AsyncThrowingStream<[[Float]], any Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) { [self] in
                do {
                    try render { chunk in
                        try Task.checkCancellation()
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func append(_ stereo: PlanarBuffer, from offset: Int, count: Int, to chunk: inout [[Float]]) {
        let l = UnsafeBufferPointer(start: stereo[0] + offset, count: count)
        let r = UnsafeBufferPointer(start: stereo[1] + offset, count: count)
        switch options.channelCount {
        case 1:
            let old = chunk[0].count
            chunk[0].append(contentsOf: repeatElement(0, count: count))
            chunk[0].withUnsafeMutableBufferPointer { dst in
                var half: Float = 0.5
                vDSP_vasm(l.base, 1, r.base, 1, &half, dst.base + old, 1, vDSP_Length(count))
            }
        default:
            chunk[0].append(contentsOf: l)
            chunk[1].append(contentsOf: r)
            for c in 2..<max(chunk.count, 2) { chunk[c].append(contentsOf: repeatElement(0, count: count)) }
        }
    }
}

/// Mapping between timeline time and output (playback) time under a time track.
public enum TimeTrackMap {
    /// Speed factor (1 = normal) of a time-track envelope (percent) at timeline time `t`.
    public static func speed(at t: Double, envelope: Envelope) -> Double {
        min(max(envelope.value(at: t) / 100, 0.01), 10)
    }

    /// Seconds of output needed to play timeline `[t0, t1)` (∫ dt / speed(t)).
    public static func outputDuration(from t0: Double, to t1: Double, envelope: Envelope?, playSpeed: Double = 1) -> Double {
        guard t1 > t0 else { return 0 }
        guard let envelope, !(envelope.points.isEmpty && envelope.defaultValue == 100) else { return (t1 - t0) / playSpeed }
        let steps = max(Int(((t1 - t0) * 1_000).rounded(.up)), 16)
        let h = (t1 - t0) / Double(steps)
        var sum = 0.0
        for i in 0..<steps {
            // Midpoint rule on 1 ms steps.
            let t = t0 + (Double(i) + 0.5) * h
            sum += h / speed(at: t, envelope: envelope)
        }
        return sum / playSpeed
    }

    /// Timeline time reached after `seconds` of output starting at timeline `t0`.
    public static func timelineTime(afterOutput seconds: Double, from t0: Double, envelope: Envelope?, playSpeed: Double = 1) -> Double {
        guard let envelope, !(envelope.points.isEmpty && envelope.defaultValue == 100) else { return t0 + seconds * playSpeed }
        let h = 0.001
        var t = t0, elapsed = 0.0
        while elapsed < seconds {
            let step = min(h, seconds - elapsed)
            t += step * speed(at: t, envelope: envelope) * playSpeed
            elapsed += step
        }
        return t
    }
}
