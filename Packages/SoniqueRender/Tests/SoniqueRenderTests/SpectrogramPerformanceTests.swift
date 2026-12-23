import CoreGraphics
import Foundation
@preconcurrency import Metal
import SoniqueCore
import Synchronization
import Testing
@testable import SoniqueRender

@Suite(.enabled(if: isReleaseBuild, "timing budgets are measured in release builds"))
struct SpectrogramPerformanceTests {
    /// 10-minute stereo track at 48 kHz: a slow chirp plus noise.
    static func tenMinuteStereo(_ store: BlockStore) throws -> [SampleSequence] {
        let n = 48_000 * 600
        var left = [Float](repeating: 0, count: n)
        var phase = 0.0
        for i in 0..<n {
            phase += 2 * .pi * (100 + Double(i) / Double(n) * 8000) / 48_000
            left[i] = Float(sin(phase)) * 0.4
        }
        let noise = TestSignal.noise(n, seed: 42, amp: 0.1)
        var right = left
        for i in 0..<n {
            left[i] += noise[i]
            right[i] = right[i] * 0.5 - noise[i]
        }
        return [try store.writeSequence(left), try store.writeSequence(right)]
    }

    func run(settings: SpectrogramSettings, label: String, enforce: Bool) async throws {
        let store = try BlockStore.temporary()
        let channels = try Self.tenMinuteStereo(store)
        let clip = Clip(name: "long", start: 0, sampleRate: 48_000, channels: channels)
        var view = TrackViewSettings()
        view.mode = .spectrogram
        view.spectrogram = settings
        let lane = TimelineLane(id: UUID(), y: 0, height: 400, view: view, channelCount: 2, color: .rgb(0x5B5FEF),
                                clips: [TimelineClip(clip: clip, headerHeight: 0, color: .rgb(0x5B5FEF))])
        let width: CGFloat = 1600
        let scene = TimelineScene(store: store, projectRate: 48_000, pointsPerSecond: Double(width) / 600, lanes: [lane])
        let cache = SpectrogramTileCache(device: MTLCreateSystemDefaultDevice())
        let firstReady = Mutex<Double?>(nil)
        let builder = FrameBuilder(tileCache: cache)

        let start = CFAbsoluteTimeGetCurrent()
        await cache.addTileReadyHandler { _ in
            firstReady.withLock { if $0 == nil { $0 = CFAbsoluteTimeGetCurrent() } }
        }
        builder.build(scene: scene, size: CGSize(width: width, height: 400), scale: 2)
        try await Task.sleep(for: .milliseconds(1))
        await cache.waitUntilIdle()
        let all = CFAbsoluteTimeGetCurrent() - start
        let first = (firstReady.withLock { $0 } ?? CFAbsoluteTimeGetCurrent()) - start

        let t1 = CFAbsoluteTimeGetCurrent()
        builder.build(scene: scene, size: CGSize(width: width, height: 400), scale: 2)
        let cachedFrame = CFAbsoluteTimeGetCurrent() - t1
        let tiles = builder.spectrogramCalls.count
        print(String(format: "[perf] spectrogram %@, 10-min stereo @%.0f pt×2: first tile %.1f ms, all %d tiles %.1f ms, cached frame build %.2f ms, %.1f MB",
                     label, Double(width), first * 1000, tiles, all * 1000, cachedFrame * 1000, Double(cache.memoryUsage) / 1_048_576))
        #expect(tiles == 28)
        #expect(builder.fallbackCalls.isEmpty)
        #expect(cachedFrame < 0.004)
        if enforce {
            #expect(first < 0.2)
            #expect(all < 2)
        }
    }

    @Test func defaultSettingsMeetTheBudget() async throws {
        try await run(settings: SpectrogramSettings(), label: "Frequencies/2048", enforce: true)
    }

    @Test func heavySettingsAreReported() async throws {
        var s = SpectrogramSettings()
        s.algorithm = .reassignment
        s.windowSize = 4096
        try await run(settings: s, label: "Reassignment/4096", enforce: false)
        var p = SpectrogramSettings()
        p.algorithm = .pitchEAC
        p.windowSize = 4096
        try await run(settings: p, label: "Pitch EAC/4096", enforce: false)
    }
}
