import CoreGraphics
import Foundation
import SoniqueCore
import Synchronization
import Testing
@testable import SoniqueRender

@Suite struct FrameBuilderTests {
    func scene(lanes n: Int, store: BlockStore, pps: Double) throws -> TimelineScene {
        var lanes: [TimelineLane] = []
        for i in 0..<n {
            let a = try store.writeSequence(TestSignal.noise(480_000, seed: UInt32(100 + i), amp: 0.5))
            let b = try store.writeSequence(TestSignal.noise(480_000, seed: UInt32(200 + i), amp: 0.5))
            let clip = Clip(name: "c", start: 0, sampleRate: 48_000, channels: [a, b])
            lanes.append(TimelineLane(id: UUID(), y: CGFloat(i) * 60, height: 60, channelCount: 2, color: .rgb(0x5B5FEF),
                                      clips: [TimelineClip(clip: clip, headerHeight: 14, color: .rgb(0x5B5FEF))]))
        }
        return TimelineScene(store: store, projectRate: 48_000, pointsPerSecond: pps, lanes: lanes)
    }

    @Test func zoomStepDrawsPreviousBucketWhileComputing() async throws {
        let store = try BlockStore.temporary()
        var s = try scene(lanes: 6, store: store, pps: 160)
        let builder = FrameBuilder(tileCache: nil, columnCache: WaveformColumnCache(byteLimit: 1 << 26))
        let done = Mutex(0)
        builder.onAsyncContent = { done.withLock { $0 += 1 } }
        let size = CGSize(width: 1600, height: 400)
        builder.build(scene: s, size: size, scale: 2)
        let coldWidth = builder.waveCalls[0].uniform.geom.y
        #expect(builder.waveCalls.count == 12)
        #expect(done.withLock { $0 } == 0, "first frame computes synchronously")

        s.pointsPerSecond = 160 * 1.5
        builder.build(scene: s, size: size, scale: 2)
        // Previous bucket drawn (same column width in samples ⇒ width scales with zoom).
        let fallbackWidth = builder.waveCalls[0].uniform.geom.y
        #expect(abs(fallbackWidth - coldWidth * 1.5) < 1e-3)
        for _ in 0..<500 where done.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(done.withLock { $0 } > 0)
        builder.build(scene: s, size: size, scale: 2)
        let newWidth = builder.waveCalls[0].uniform.geom.y
        #expect(newWidth < fallbackWidth && newWidth >= 0.5 - 1e-3, "new bucket is ≥ 1 px wide: \(newWidth) pt")
    }

    @Test func layoutMatchesDrawnClipGeometry() throws {
        let store = try BlockStore.temporary()
        let s = try scene(lanes: 2, store: store, pps: 100)
        let lane = s.lanes[1]
        let areas = TimelineLayout.areas(of: lane.clips[0], in: lane, scene: s)
        #expect(areas.body == CGRect(x: 0, y: 61, width: 1000, height: 58))
        #expect(areas.header.height == 14)
        #expect(areas.waveform == CGRect(x: 0, y: 75, width: 1000, height: 44))
        #expect(areas.spectrogram == nil)
        #expect(TimelineLayout.channelRect(1, of: 2, in: areas.waveform ?? .zero).minY == 97)
        var multi = lane
        multi.view.mode = .multiview
        multi.view.multiviewSplit = 0.25
        let m = TimelineLayout.areas(of: multi.clips[0], in: multi, scene: s)
        #expect(m.waveform?.height == 11 && m.spectrogram?.height == 33)
    }

    @Test func offscreenLanesAndClipsAreCulled() throws {
        let store = try BlockStore.temporary()
        var s = try scene(lanes: 3, store: store, pps: 100)
        s.verticalOffset = 70 // first lane scrolled off the top
        s.visibleStart = 20 // clips end at 10 s
        let builder = FrameBuilder(tileCache: nil)
        builder.build(scene: s, size: CGSize(width: 800, height: 100), scale: 2)
        #expect(builder.waveCalls.isEmpty)
        #expect(builder.backgrounds.count == 2 * 2) // two visible lanes × (background + separator)
    }
}
