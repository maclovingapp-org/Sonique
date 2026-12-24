import Foundation
import os
import SoniqueCore
import SoniqueDSP

/// What a snapshot should contain.
struct SnapshotOptions: Sendable {
    var soloMode: SoloMode = .additive
    /// Render only these tracks (mixdown of a subset); nil = all audio tracks.
    var trackFilter: Set<TrackID>?
    var includeMasterEffects = true
    /// Largest block the mixer will render at once (effects are prepared for it).
    var maxFrames = TimelineMixer.defaultMaxFrames
    /// Honour per-track input monitoring flags.
    var monitoring = true
}

/// Owner of an immutable render snapshot: the arena holding the plain-old-data view the
/// audio thread reads, plus strong references to everything that view points at (mapped
/// sample blocks, effect processors, delay lines). Released only off the audio thread.
final class RenderSnapshot: @unchecked Sendable {
    let arena: SnapshotArena
    let rt: UnsafeMutablePointer<SnapshotRT>
    /// Mapped blocks referenced by span lists (index = `SpanList.blockIndex`).
    let blocks: [SampleBlock]
    let retained: [AnyObject]
    /// Track IDs in render order (index into `SnapshotRT.tracks`).
    let trackIDs: [TrackID]
    let trackRuntimes: [TrackID: TrackRuntime]
    let masterRuntime: TrackRuntime
    let sampleRate: Double
    let timeTrack: Envelope?
    /// The first block that could not be read (missing or damaged); its audio plays as silence.
    var unreadableBlock: BlockID?

    init(arena: SnapshotArena, rt: UnsafeMutablePointer<SnapshotRT>, blocks: [SampleBlock], retained: [AnyObject], trackIDs: [TrackID], trackRuntimes: [TrackID: TrackRuntime], masterRuntime: TrackRuntime, sampleRate: Double, timeTrack: Envelope?) {
        self.arena = arena
        self.rt = rt
        self.blocks = blocks
        self.retained = retained
        self.trackIDs = trackIDs
        self.trackRuntimes = trackRuntimes
        self.masterRuntime = masterRuntime
        self.sampleRate = sampleRate
        self.timeTrack = timeTrack
    }

    var totalLatency: Int { rt.pointee.totalLatency }
    var projectEnd: Int64 { rt.pointee.projectEnd }

    /// Conservative chain decay allowance. Serial effects add tails; parallel tracks use the longest.
    /// Bound pathological/infinite feedback and third-party declarations to two minutes.
    var effectTailFrames: Int {
        let limit = Int(sampleRate * 120)
        func chain(_ slots: UnsafeMutablePointer<EffectSlot>, _ count: Int) -> Int {
            var frames = 0
            for i in 0..<count where slots[i].wet > 0 {
                frames = min(limit, frames + min(limit, max(slots[i].processor.tailFrames, 0)))
            }
            return frames
        }
        let s = rt.pointee
        var longest = 0
        var hasAudio = false
        for i in 0..<s.trackCount where s.tracks[i].audible && s.tracks[i].clipCount > 0 {
            hasAudio = true
            longest = max(longest, chain(s.tracks[i].effects, s.tracks[i].effectCount))
        }
        return hasAudio ? min(limit, longest + chain(s.masterEffects, s.masterEffectCount)) : 0
    }
}

/// Builds render snapshots from the project model, off the audio thread.
///
/// Keeps processor and track runtimes between builds so that effects whose instance ID and
/// structure are unchanged are reused (only their parameters are pushed), preserving reverb
/// tails and filter state across edits. Not thread-safe: use from one queue.
final class SnapshotBuilder {
    let factory: RealtimeEffectFactory
    private var effectPool: [UUID: EffectRuntime] = [:]
    private var enabledEffects: Set<UUID> = []
    private var trackPool: [TrackID: TrackRuntime] = [:]
    private var master: TrackRuntime?
    private var blockCache: [BlockID: SampleBlock] = [:]
    private static let log = Logger(subsystem: "com.macloving.sonique", category: "SnapshotBuilder")
    private static let signposter = OSSignposter(subsystem: "com.macloving.sonique", category: "SnapshotBuilder")

    init(factory: @escaping RealtimeEffectFactory) {
        self.factory = factory
    }

    func build(project: Project, store: BlockStore, options: SnapshotOptions) -> RenderSnapshot {
        let state = SnapshotBuilder.signposter.beginInterval("Build snapshot")
        defer { SnapshotBuilder.signposter.endInterval("Build snapshot", state) }
        let sr = project.sampleRate
        let arena = SnapshotArena()
        var ctx = BuildContext(arena: arena, store: store, sampleRate: sr, maxFrames: options.maxFrames, previousBlocks: blockCache)
        let audible = MixMath.audibleTracks(project.tracks, soloMode: options.soloMode)
        let tracks = project.tracks.filter { $0.kind == .audio && (options.trackFilter?.contains($0.id) ?? true) }

        var newTrackPool: [TrackID: TrackRuntime] = [:]
        var newEffectPool: [UUID: EffectRuntime] = [:]
        var newEnabled: Set<UUID> = []
        var renders = [TrackRender]()
        var chainLatencies = [Int]()
        var projectEnd: Int64 = 0

        for track in tracks {
            let channels = max(1, min(track.channelCount, TimelineMixer.maxTrackChannels))
            let runtime = trackPool[track.id].flatMap { $0.channelCount == channels ? $0 : nil } ?? TrackRuntime(channels: channels, maxFrames: options.maxFrames)
            newTrackPool[track.id] = runtime
            ctx.retained.append(runtime)
            let (clips, clipCount, end) = buildClips(track, channels: channels, ctx: &ctx)
            projectEnd = max(projectEnd, end)
            let regions = OverlapResolver.resolve(clips.spans)
            let regionPtr = arena.allocate(RenderRegion.self, count: regions.count)
            let maxEnd = arena.allocate(Int64.self, count: regions.count)
            var running = Int64.min
            for (i, r) in regions.enumerated() {
                (regionPtr + i).initialize(to: RenderRegion(start: r.start, end: r.end, clip: r.clip, rampA: r.rampA, rampB: r.rampB))
                running = max(running, r.end)
                (maxEnd + i).initialize(to: running)
            }
            let gains = MixMath.trackGains(channelCount: channels, gainDB: track.gainDB, pan: track.pan)
            let chain = track.effectsBypassed ? [] : track.effects
            let (slots, latency) = buildChain(chain, channels: channels, sampleRate: sr, maxFrames: options.maxFrames, pool: &newEffectPool, enabled: &newEnabled, ctx: &ctx)
            chainLatencies.append(latency)
            let inputs = (0..<channels).map { c -> Int32 in
                let map = track.inputChannels
                guard !map.isEmpty else { return Int32(c) }
                return Int32(c < map.count ? map[c] : map[map.count - 1])
            }
            renders.append(TrackRender(
                channelCount: channels, clips: clips.pointer, clipCount: clipCount,
                regions: regionPtr, regionMaxEnd: maxEnd, regionCount: regions.count,
                audible: audible.contains(track.id),
                gainL: arena.copy(gains.map { Float($0.left) }), gainR: arena.copy(gains.map { Float($0.right) }),
                effects: slots.pointer, effectCount: slots.count,
                compensationDelay: 0, compensation: nil,
                monitorInputs: arena.copy(inputs), isMonitoring: options.monitoring && track.isMonitoring,
                runtime: runtime))
        }
        // Plugin delay compensation: delay every shorter chain up to the longest one.
        let maxLatency = chainLatencies.max() ?? 0
        for i in renders.indices {
            let delay = maxLatency - chainLatencies[i]
            renders[i].compensationDelay = delay
            if delay > 0 {
                let rt = renders[i].runtime
                rt.prepareCompensation(frames: delay)
                if let line = rt.compensation {
                    renders[i].compensation = line
                    ctx.retained.append(line)
                }
            }
        }
        let masterRuntime = master ?? TrackRuntime(channels: 2, maxFrames: options.maxFrames)
        master = masterRuntime
        ctx.retained.append(masterRuntime)
        let masterChain = (options.includeMasterEffects && !project.masterEffectsBypassed) ? project.masterEffects : []
        let (masterSlots, masterLatency) = buildChain(masterChain, channels: 2, sampleRate: sr, maxFrames: options.maxFrames, pool: &newEffectPool, enabled: &newEnabled, ctx: &ctx)

        let timeTrack = project.timeTrack.map(\.timeEnvelope)
        let hasTimeTrack = timeTrack.map { !($0.points.isEmpty && $0.defaultValue == 100) } ?? false
        let rt = arena.allocate(SnapshotRT.self, count: 1)
        rt.initialize(to: SnapshotRT(
            sampleRate: sr,
            tracks: arena.copy(renders), trackCount: renders.count,
            masterEffects: masterSlots.pointer, masterEffectCount: masterSlots.count,
            masterGain: Float(Decibels.toLinear(project.masterGainDB)),
            masterRuntime: masterRuntime,
            totalLatency: maxLatency + masterLatency,
            projectEnd: projectEnd,
            hasTimeTrack: hasTimeTrack,
            timeTrack: EnvelopeTable.make(timeTrack ?? Envelope(defaultValue: 100), arena: arena),
            secondsPerBeat: project.secondsPerBeat,
            beatsPerBar: max(project.timeSignature.upper, 1)))

        trackPool = newTrackPool
        effectPool = newEffectPool
        enabledEffects = newEnabled
        blockCache = ctx.blockMap
        let snapshot = RenderSnapshot(
            arena: arena, rt: rt, blocks: ctx.blocks, retained: ctx.retained,
            trackIDs: tracks.map(\.id), trackRuntimes: newTrackPool, masterRuntime: masterRuntime,
            sampleRate: sr, timeTrack: hasTimeTrack ? timeTrack : nil)
        snapshot.unreadableBlock = ctx.unreadableBlock
        rt.pointee.projectEnd += Int64(snapshot.effectTailFrames)
        return snapshot
    }

    /// Drops cached block mappings (memory pressure).
    func trimCaches() { blockCache.removeAll(keepingCapacity: false) }

    // MARK: Clips

    private struct BuiltClips {
        var pointer: UnsafeMutablePointer<ClipRender>
        var spans: [OverlapResolver.ClipSpan]
    }

    private func buildClips(_ track: Track, channels: Int, ctx: inout BuildContext) -> (BuiltClips, Int, Int64) {
        let sr = ctx.sampleRate
        let ptr = ctx.arena.allocate(ClipRender.self, count: track.clips.count)
        var spans = [OverlapResolver.ClipSpan]()
        var end: Int64 = 0
        for (i, clip) in track.clips.enumerated() {
            let useCache = clip.hasValidCache(projectRate: sr)
            let sequences = useCache ? (clip.renderCache?.channels ?? clip.channels) : clip.channels
            let t0 = Int64((clip.start * sr).rounded())
            let t1 = Int64((clip.end * sr).rounded())
            let offset = useCache ? Int64(((clip.start - clip.sourceStart) * sr).rounded()) : clip.trimStart
            let lists = ctx.arena.allocate(SpanList.self, count: sequences.count)
            for (c, seq) in sequences.enumerated() { (lists + c).initialize(to: ctx.spanList(seq)) }
            let gain = ClipGain(
                staticGain: Decibels.toLinear(clip.gainDB),
                envelope: EnvelopeTable.make(clip.envelope, arena: ctx.arena),
                start: clip.start, end: clip.end, sourceStart: clip.sourceStart,
                fadeInLength: clip.fadeIn.length, fadeInShape: clip.fadeIn.shape,
                fadeOutLength: clip.fadeOut.length, fadeOutShape: clip.fadeOut.shape)
            (ptr + i).initialize(to: ClipRender(timelineStart: t0, sourceOffset: offset, channels: lists, channelCount: sequences.count, gain: gain))
            spans.append(.init(start: t0, end: sequences.isEmpty ? t0 : t1, crossfade: clip.crossfadeOverlaps))
            if !sequences.isEmpty { end = max(end, t1) }
        }
        return (BuiltClips(pointer: ptr, spans: spans), track.clips.count, end)
    }

    // MARK: Effects

    private func buildChain(_ chain: [EffectInstance], channels: Int, sampleRate: Double, maxFrames: Int, pool: inout [UUID: EffectRuntime], enabled: inout Set<UUID>, ctx: inout BuildContext) -> ((pointer: UnsafeMutablePointer<EffectSlot>, count: Int), Int) {
        var slots = [EffectSlot]()
        var latency = 0
        for instance in chain {
            let key = EffectRuntime.key(for: instance, sampleRate: sampleRate, maxFrames: maxFrames, channels: channels)
            let runtime: EffectRuntime
            // An instance ID seen twice in one build (duplicated chains) gets its own processor.
            let duplicate = pool[instance.id] != nil
            if !duplicate, let existing = effectPool[instance.id], existing.key == key {
                runtime = existing
                if existing.parameters != instance.parameters {
                    existing.processor.setParameters(instance.parameters)
                    existing.parameters = instance.parameters
                }
            } else if let made = factory(instance, sampleRate, maxFrames, channels) {
                runtime = EffectRuntime(key: key, processor: made, parameters: instance.parameters)
            } else {
                SnapshotBuilder.log.error("Effect \(instance.effectID, privacy: .public) has no real-time processor; skipped")
                continue
            }
            if !duplicate { pool[instance.id] = runtime }
            ctx.retained.append(runtime)
            guard instance.isEnabled else { continue }
            if !duplicate, effectPool[instance.id] === runtime, !enabledEffects.contains(instance.id) {
                // Re-enabled: its state is stale. It is not being processed by any live snapshot.
                runtime.processor.reset()
            }
            enabled.insert(instance.id)
            let wet = Float(min(max(instance.wetDry, 0), 1))
            let lat = max(runtime.processor.latencyFrames, 0)
            var dry: ChannelDelay?
            if wet < 1, lat > 0 {
                runtime.prepareDryDelay(latency: lat)
                dry = runtime.dryDelay
                if let d = dry { ctx.retained.append(d) }
            }
            slots.append(EffectSlot(processor: runtime.processor, dryDelay: dry, wet: wet, latency: lat))
            latency += lat
        }
        return ((ctx.arena.copy(slots), slots.count), latency)
    }
}

/// Mutable state threaded through one build.
private struct BuildContext {
    let arena: SnapshotArena
    let store: BlockStore
    let sampleRate: Double
    let maxFrames: Int
    let previousBlocks: [BlockID: SampleBlock]
    var blocks: [SampleBlock] = []
    var blockIndex: [BlockID: Int32] = [:]
    var blockMap: [BlockID: SampleBlock] = [:]
    var retained: [AnyObject] = []
    var unreadableBlock: BlockID?
    private static let log = Logger(subsystem: "com.macloving.sonique", category: "SnapshotBuilder")

    init(arena: SnapshotArena, store: BlockStore, sampleRate: Double, maxFrames: Int, previousBlocks: [BlockID: SampleBlock]) {
        self.arena = arena
        self.store = store
        self.sampleRate = sampleRate
        self.maxFrames = maxFrames
        self.previousBlocks = previousBlocks
    }

    private mutating func block(_ id: BlockID) -> (SampleBlock, Int32)? {
        if let i = blockIndex[id] { return (blocks[Int(i)], i) }
        let b: SampleBlock
        if let cached = previousBlocks[id] {
            b = cached
        } else {
            do {
                b = try store.block(id)
            } catch {
                BuildContext.log.error("Missing block \(id.hex, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        let i = Int32(blocks.count)
        blocks.append(b)
        blockIndex[id] = i
        blockMap[id] = b
        return (b, i)
    }

    mutating func spanList(_ seq: SampleSequence) -> SpanList {
        let n = seq.blocks.count
        let starts = arena.allocate(Int64.self, count: n + 1)
        let samples = arena.allocate(UnsafePointer<Float>?.self, count: n)
        let indices = arena.allocate(Int32.self, count: n)
        let offsets = arena.allocate(Int32.self, count: n)
        var pos: Int64 = 0
        for (i, ref) in seq.blocks.enumerated() {
            (starts + i).initialize(to: pos)
            var pointer: UnsafePointer<Float>?
            var index: Int32 = -1
            if !ref.id.isSilence {
                if let (b, bi) = block(ref.id), ref.offset >= 0, ref.offset + ref.count <= b.count {
                    pointer = b.samples + ref.offset
                    index = bi
                } else if unreadableBlock == nil {
                    unreadableBlock = ref.id
                }
            }
            (samples + i).initialize(to: pointer)
            (indices + i).initialize(to: index)
            (offsets + i).initialize(to: Int32(clamping: ref.offset))
            pos += Int64(ref.count)
        }
        (starts + n).initialize(to: pos)
        return SpanList(starts: starts, samples: samples, blockIndex: indices, blockOffset: offsets, count: n, length: pos)
    }
}
