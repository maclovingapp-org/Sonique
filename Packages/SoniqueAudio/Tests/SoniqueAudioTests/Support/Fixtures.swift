import Foundation
import SoniqueCore
import SoniqueDSP
@testable import SoniqueAudio

/// Builders for projects, clips and engine cores used across the engine tests.
enum Fixture {
    static let rate = 48_000.0

    static func store() throws -> BlockStore { try BlockStore.temporary() }

    static func sine(_ hz: Double, count: Int, amplitude: Float = 0.5, phase: Double = 0) -> [Float] {
        (0..<count).map { amplitude * Float(sin(2 * .pi * hz * Double($0) / rate + phase)) }
    }

    static func ramp(_ count: Int, from a: Float = -0.9, to b: Float = 0.9) -> [Float] {
        (0..<count).map { a + (b - a) * Float($0) / Float(max(count - 1, 1)) }
    }

    static func constant(_ value: Float, count: Int) -> [Float] { [Float](repeating: value, count: count) }

    /// A clip holding `channels` at `start` seconds.
    static func clip(_ channels: [[Float]], start: Double, store: BlockStore, name: String = "Clip") throws -> Clip {
        let seqs = try channels.map { try store.writeSequence($0) }
        return Clip(name: name, start: start, sampleRate: rate, channels: seqs)
    }

    static func track(_ name: String = "Track", channels: Int = 1, clips: [Clip] = []) -> Track {
        var t = Track.audio(name: name, channels: channels)
        t.clips = clips
        return t
    }

    static func project(_ tracks: [Track]) -> Project { Project(sampleRate: rate, tracks: tracks) }

    /// Builds and publishes a snapshot on `core`.
    @discardableResult
    static func publish(_ project: Project, store: BlockStore, on core: EngineCore, builder: SnapshotBuilder, options: SnapshotOptions = SnapshotOptions()) -> RenderSnapshot {
        let snap = builder.build(project: project, store: store, options: options)
        core.snapshots.publish(snap, view: UnsafeMutableRawPointer(snap.rt))
        return snap
    }

    /// Starts playback of `[start, end)` samples on the core.
    static func play(_ core: EngineCore, from start: Int64, to end: Int64 = .max, loop: Bool = false, speed: Double = 1) {
        var cmd = EngineCommand(.play)
        cmd.plan = PlayPlan([PlaySegment(start: start, end: end)], loop: loop, stopAtProjectEnd: end == .max)
        cmd.value = speed
        core.commands.push(cmd)
    }

    /// Runs the render callback for `total` frames in blocks of `block`; returns stereo output.
    static func render(_ core: EngineCore, frames total: Int, block: Int = 512, channels: Int = 2) -> [[Float]] {
        var out = [[Float]](repeating: [Float](repeating: 0, count: total), count: channels)
        let table = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: channels)
        defer { table.deallocate() }
        let scratch = PlanarBuffer(channels: channels, capacity: block)
        var done = 0
        while done < total {
            let n = min(block, total - done)
            for c in 0..<channels { table[c] = scratch[c] }
            core.renderOutput(UnsafePointer(table), channelCount: channels, frames: n, hostTime: 0)
            for c in 0..<channels {
                for i in 0..<n { out[c][done + i] = scratch[c][i] }
            }
            done += n
        }
        return out
    }

    /// A fresh core and builder with the given effect factory.
    static func core(factory: @escaping RealtimeEffectFactory = TestEffects.factory) -> (EngineCore, SnapshotBuilder) {
        (EngineCore(sampleRate: rate), SnapshotBuilder(factory: factory))
    }

    /// `ClipRenderCache` has no public initializer; build one through its Codable form.
    static func renderCache(key: String, channels: [SampleSequence], sampleRate: Double) throws -> ClipRenderCache {
        struct Mirror: Encodable {
            var key: String
            var channels: [SampleSequence]
            var sampleRate: Double
        }
        let data = try JSONEncoder().encode(Mirror(key: key, channels: channels, sampleRate: sampleRate))
        return try JSONDecoder().decode(ClipRenderCache.self, from: data)
    }

    static func maxAbsDifference(_ a: [Float], _ b: [Float]) -> Float {
        var m: Float = 0
        for i in 0..<min(a.count, b.count) { m = max(m, abs(a[i] - b[i])) }
        return m
    }
}
