import CoreGraphics
import Foundation
import SoniqueCore
import Testing
@testable import SoniqueRender

/// Drawing a two-hour stereo file: opening it, scrolling, and zooming. Blocks are reused so the test needs
/// a few megabytes of disk instead of gigabytes; the number of block references is the real one.
@Suite(.serialized) struct LongFilePerformanceTests {
    static func longSequence(_ store: BlockStore, seed: UInt32) throws -> SampleSequence {
        var refs: [BlockRef] = []
        for i in 0..<8 { refs += try store.writeSequence(TestSignal.noise(BlockStore.maxBlockSamples, seed: seed + UInt32(i), amp: 0.5)).blocks }
        let count = 7_200 * 48_000 / BlockStore.maxBlockSamples
        return SampleSequence(blocks: (0..<count).map { refs[$0 % refs.count] })
    }

    func measure(stretched: Bool) throws -> (cold: Duration, frame: Duration, worst: Duration) {
        let store = try BlockStore.temporary()
        defer { try? FileManager.default.removeItem(at: store.workingDirectory) }
        let channels = [try Self.longSequence(store, seed: 1), try Self.longSequence(store, seed: 50)]
        var clip = Clip(name: "Long", start: 0, sampleRate: 48_000, channels: channels)
        if stretched {
            clip.stretch = 1.1
            clip = try clip.withRenderCache(channels: channels, projectRate: 48_000)
        }
        let lane = TimelineLane(id: UUID(), y: 0, height: 200, channelCount: 2, color: .rgb(0x5B5FEF),
                                clips: [TimelineClip(clip: clip, headerHeight: 14, color: .rgb(0x5B5FEF))])
        var s = TimelineScene(store: store, projectRate: 48_000, pointsPerSecond: 1600 / clip.duration, lanes: [lane])
        let builder = FrameBuilder(tileCache: nil, columnCache: WaveformColumnCache(byteLimit: 1 << 26))
        let size = CGSize(width: 1600, height: 400), clock = ContinuousClock()
        let cold = clock.measure { builder.build(scene: s, size: size, scale: 2) }
        s.pointsPerSecond = 50
        var frames: [Duration] = []
        for f in 0..<200 {
            s.visibleStart = 3_000 + Double(f) * 0.4
            frames.append(clock.measure { builder.build(scene: s, size: size, scale: 2) })
        }
        return (cold, frames.reduce(.zero, +) / frames.count, frames.max() ?? .zero)
    }

    @Test(.enabled(if: isReleaseBuild, "timing budgets are measured in release builds"), arguments: [false, true]) func twoHourFileScrollsWithinAFrame(stretched: Bool) throws {
        let r = try measure(stretched: stretched)
        print("[perf] two-hour stereo, stretched \(stretched): whole file \(r.cold), scroll mean \(r.frame), worst \(r.worst)")
        #expect(r.frame < .milliseconds(8))
    }
}
