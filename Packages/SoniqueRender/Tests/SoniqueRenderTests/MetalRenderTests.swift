import CoreGraphics
import Foundation
@preconcurrency import Metal
import SoniqueCore
import Testing
@testable import SoniqueRender

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "requires a Metal device"))
struct MetalRenderTests {
    let indigo = SIMD4<Float>.rgb(0x5B5FEF)

    func lane(_ clip: Clip, mode: TrackViewMode = .waveform, channels: Int = 1, configure: (inout TrackViewSettings) -> Void = { _ in }) -> TimelineLane {
        var view = TrackViewSettings()
        view.mode = mode
        configure(&view)
        return TimelineLane(id: UUID(), y: 0, height: 200, view: view, channelCount: channels, color: indigo,
                            clips: [TimelineClip(clip: clip, headerHeight: 20, color: indigo)])
    }

    @Test func waveformPixelsWhereAudioIsBackgroundElsewhere() async throws {
        let store = try BlockStore.temporary()
        let seq = try store.writeSequence(TestSignal.sine(96_000, freq: 1000, amp: 0.5))
        let clip = Clip(name: "tone", start: 0, sampleRate: 48_000, channels: [seq])
        let off = try #require(try await Offscreen.make(size: CGSize(width: 400, height: 200)))
        let scene = TimelineScene(store: store, projectRate: 48_000, pointsPerSecond: 100, lanes: [lane(clip)], palette: .light)
        #expect(off.render(scene))

        let p = RenderPalette.light
        let colors = ClipColors(clip: indigo, laneBackground: p.laneBackground, style: .modern, isDark: false, palette: p)
        // Clip spans x 0…200; content area y 21…199 (centre 110, half-height 89).
        #expect(near(off.pixel(300, 100), p.laneBackground), "right of the clip is lane background")
        #expect(near(off.pixel(300, 10), p.laneBackground))
        let centre = off.pixel(100, 110)
        #expect(near(centre, colors.wave) || near(centre, colors.rms), "waveform at the centre line: \(centre)")
        #expect(!near(centre, p.laneBackground) && !near(centre, colors.body))
        // |amplitude| 0.5 reaches ±44.5 pt; y = 40 (n ≈ 0.79) is clip body, not waveform.
        #expect(near(off.pixel(100, 40), colors.body), "above the peak is clip body: \(off.pixel(100, 40))")
        #expect(near(off.pixel(100, 180), colors.body))
        #expect(near(off.pixel(100, 10), colors.header), "header band")
        // Inside the band near the peak (n ≈ 0.45) is waveform colour.
        let nearPeak = off.pixel(100, 110 - 40)
        #expect(near(nearPeak, colors.wave) || near(nearPeak, colors.rms))
    }

    @Test func spectrogramShowsToneAndPlaceholderFills() async throws {
        let store = try BlockStore.temporary()
        let seq = try store.writeSequence(TestSignal.sine(96_000, freq: 3000, amp: 0.5))
        let clip = Clip(name: "tone", start: 0, sampleRate: 48_000, channels: [seq])
        let cache = SpectrogramTileCache()
        let off = try #require(try await Offscreen.make(size: CGSize(width: 400, height: 200), cache: cache))
        let l = lane(clip, mode: .spectrogram)
        let scene = TimelineScene(store: store, projectRate: 48_000, pointsPerSecond: 100, lanes: [l], palette: .dark, isDark: true)
        off.render(scene)
        // Before tiles arrive, the spectrogram area shows the lane background placeholder.
        let fs = FrequencyScale(l.view.spectrogram, sampleRate: 48_000)
        let yTone = 21 + fs.y(forHz: 3000, height: 178)
        let yQuiet = 21 + fs.y(forHz: 150, height: 178)
        #expect(near(off.pixel(100, yQuiet), RenderPalette.dark.laneBackground))
        try await Task.sleep(for: .milliseconds(20))
        await cache.waitUntilIdle()
        off.render(scene)
        let tone = off.pixel(100, yTone), quiet = off.pixel(100, yQuiet)
        #expect(Colormap.luminance(tone) > 0.6, "tone row is bright: \(tone)")
        #expect(Colormap.luminance(quiet) < 0.05, "quiet row is dark: \(quiet)")
        #expect(near(off.pixel(300, yTone), RenderPalette.dark.laneBackground), "no spectrogram outside the clip")
    }

    @Test func overlaysSampleZoomAndAnimationState() async throws {
        let store = try BlockStore.temporary()
        var samples = TestSignal.sine(4_800, freq: 440, amp: 0.7)
        samples[20] = 1.2
        let seq = try store.writeSequence(samples)
        var clip = Clip(name: "s", start: 0, sampleRate: 48_000, channels: [seq])
        clip.fadeIn = Fade(length: 0.01)
        let id = UUID()
        var view = TrackViewSettings()
        view.mode = .multiview
        view.waveformScale = .decibels
        let tc = TimelineClip(clip: clip, headerHeight: 20, color: indigo, isSelected: true, isRendering: true)
        let l = TimelineLane(id: id, y: 10, height: 180, view: view, channelCount: 1, color: indigo, isSelected: true, clips: [tc])
        let off = try #require(try await Offscreen.make(size: CGSize(width: 400, height: 200), cache: SpectrogramTileCache(device: nil)))
        // 5 pt per sample: sample-level drawing with dots/stems.
        let scene = TimelineScene(
            store: store, projectRate: 48_000, visibleStart: 0, pointsPerSecond: 240_000, lanes: [l],
            timeSelection: (0.0001, 0.0005, [id]), spectralSelection: (500, 4000),
            gridLines: [GridLine(time: 0.001, emphasis: 1)], palette: .light
        )
        #expect(off.render(scene, time: 1.5))
        #expect(off.renderer.isAnimating)
        let b = off.renderer.builder
        #expect(b.segments.count > 70)
        #expect(!b.dots.isEmpty)
        #expect(b.marks.contains { $0.color.x > 0.9 && $0.color.y < 0.3 }, "clipped sample is marked red")
        #expect(b.over.contains { $0.params.x == RectKind.ring.rawValue })
        #expect(b.over.contains { $0.params.x == RectKind.shimmer.rawValue })
        // Selection tint covers x 24…120 over the lane.
        let tinted = off.pixel(60, 185), plain = off.pixel(300, 185)
        #expect(!near(tinted, plain))
        // A frame with nothing animating stops the animation flag.
        var still = scene
        still.lanes[0].clips[0].isRendering = false
        off.render(still)
        #expect(!off.renderer.isAnimating)
    }

    @Test(.enabled(if: isReleaseBuild, "timing budgets are measured in release builds"))
    func twentyLaneFrameFitsTheBudget() async throws {
        let store = try BlockStore.temporary()
        var lanes: [TimelineLane] = []
        for i in 0..<20 {
            let l = try store.writeSequence(TestSignal.noise(480_000, seed: UInt32(2 * i + 1), amp: 0.6))
            let r = try store.writeSequence(TestSignal.sine(480_000, freq: 55 + Double(i), amp: 0.8))
            let clip = Clip(name: "c\(i)", start: 0, sampleRate: 48_000, channels: [l, r])
            var view = TrackViewSettings()
            view.showRMS = true
            lanes.append(TimelineLane(id: UUID(), y: CGFloat(i) * 50, height: 50, view: view, channelCount: 2, color: indigo,
                                      clips: [TimelineClip(clip: clip, headerHeight: 14, color: indigo, isSelected: i == 3)]))
        }
        let grid = (0..<40).map { GridLine(time: Double($0) * 0.25, emphasis: $0 % 4 == 0 ? 1 : 0.3) }
        var scene = TimelineScene(store: store, projectRate: 48_000, pointsPerSecond: 160, lanes: lanes, gridLines: grid, palette: .dark, isDark: true)
        let off = try #require(try await Offscreen.make(size: CGSize(width: 1600, height: 1000)))
        let coldStart = CFAbsoluteTimeGetCurrent()
        off.render(scene, readBack: false)
        let cold = CFAbsoluteTimeGetCurrent() - coldStart
        var cpu: [Double] = [], gpu: [Double] = []
        for f in 0..<60 {
            scene.visibleStart = Double(f) * 0.002 // scrolling
            off.render(scene, readBack: false)
            if f >= 5 {
                cpu.append(off.renderer.lastCPUTime)
                gpu.append(off.lastGPUTime)
            }
        }
        // Zoom steps into new column buckets (summaries warm, columns not cached).
        var zoomCPU: [Double] = []
        for z in 1...6 {
            scene.pointsPerSecond = 160 * pow(1.2, Double(z))
            off.render(scene, readBack: false)
            zoomCPU.append(off.renderer.lastCPUTime)
        }
        print(String(format: "[perf] zoom into an uncached bucket: CPU build+encode mean %.2f ms, max %.2f ms",
                     zoomCPU.reduce(0, +) / Double(zoomCPU.count) * 1000, (zoomCPU.max() ?? 0) * 1000))
        let meanCPU = cpu.reduce(0, +) / Double(cpu.count), meanGPU = gpu.reduce(0, +) / Double(gpu.count)
        let p95GPU = gpu.sorted()[Int(Double(gpu.count) * 0.95)]
        print(String(format: "[perf] 20 stereo lanes @1600×1000pt×2: first frame (cold caches) %.2f ms; steady CPU build+encode %.3f ms; GPU %.3f ms (p95 %.3f ms); %d draw calls",
                     cold * 1000, meanCPU * 1000, meanGPU * 1000, p95GPU * 1000, off.renderer.lastDrawCallCount))
        #expect(meanGPU < 0.002, "GPU draw \(meanGPU * 1000) ms")
        #expect(meanCPU + meanGPU < 0.004)
    }
}
