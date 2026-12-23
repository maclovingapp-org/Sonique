import AppKit
import CoreGraphics
import Foundation
import ImageIO
import QuartzCore
import SoniqueCore
import Testing
@testable import SoniqueRender

@Suite struct ScaleAndColorTests {
    @Test(arguments: FrequencyScale.Kind.allCases)
    func frequencyScaleRoundTrips(_ kind: FrequencyScale.Kind) {
        let fs = FrequencyScale(kind: kind, minHz: 20, maxHz: 20_000)
        let height: CGFloat = 480
        #expect(abs(fs.y(forHz: 20, height: height) - height) < 1e-9)
        #expect(abs(fs.y(forHz: 20_000, height: height)) < 1e-9)
        var lastY = CGFloat.infinity
        for i in 0...200 {
            let hz = 20 * pow(1000, Double(i) / 200)
            let y = fs.y(forHz: hz, height: height)
            #expect(y < lastY, "\(kind) not monotonic at \(hz)")
            lastY = y
            let back = fs.hz(forY: y, height: height)
            #expect(abs(back - hz) / hz < 1e-9, "\(kind): \(hz) → \(y) → \(back)")
            let p = fs.position(forHz: hz)
            #expect(abs(fs.hz(forPosition: p) - hz) / hz < 1e-9)
        }
        // Static helpers agree with the instance.
        #expect(FrequencyScale.y(forHz: 440, scale: kind, minHz: 20, maxHz: 20_000, height: height) == fs.y(forHz: 440, height: height))
        #expect(!fs.ticks(height: height).isEmpty)
    }

    @Test func frequencyScaleClampsToNyquist() {
        var s = SpectrogramSettings()
        s.maxFrequency = 40_000
        let fs = FrequencyScale(s, sampleRate: 44_100)
        #expect(fs.maxHz == 22_050)
        #expect(FrequencyScale.label(forHz: 1500) == "1.5k")
        #expect(FrequencyScale.label(forHz: 440) == "440")
    }

    @Test(arguments: [false, true])
    func amplitudeScaleRoundTrips(_ db: Bool) {
        let a = AmplitudeScale(isDecibels: db, dbRange: 60, zoom: 1, halfWave: false)
        for v in stride(from: -1.0, through: 1.0, by: 0.05) where abs(v) > 0.002 {
            let y = a.y(for: Float(v), top: 10, height: 200)
            let back = a.amplitude(forY: y, top: 10, height: 200)
            #expect(abs(back - v) < 1e-4 * max(1, abs(v)), "\(v) → \(back)")
        }
        #expect(a.y(for: 1, top: 0, height: 100) == 0)
        #expect(a.y(for: -1, top: 0, height: 100) == 100)
        let half = AmplitudeScale(isDecibels: db, halfWave: true)
        #expect(half.y(for: -1, top: 0, height: 100) == 0)
        #expect(half.y(for: 0, top: 0, height: 100) == 100)
    }

    @Test func amplitudeRulerTicks() {
        let lin = AmplitudeScale().ticks(top: 0, height: 200)
        #expect(lin.contains { $0.amplitude == 0 && $0.y == 100 && $0.isMajor })
        #expect(lin.contains { $0.amplitude == 1 && $0.y == 0 })
        #expect(lin.contains { $0.amplitude == -1 && $0.y == 200 })
        for (a, b) in zip(lin, lin.dropFirst()) { #expect(b.y - a.y >= 16 - 1e-9) }
        let db = AmplitudeScale(isDecibels: true, dbRange: 60).ticks(top: 0, height: 300)
        #expect(db.contains { $0.label == "0" && $0.y == 0 })
        #expect(db.contains { $0.label == "-∞" && $0.y == 150 })
        #expect(db.contains { $0.label == "-12" })
        let zoomed = AmplitudeScale(zoom: 0.5, halfWave: true).ticks(top: 0, height: 100)
        #expect(zoomed.first?.amplitude == 0.5 && zoomed.last?.amplitude == 0)
    }

    @MainActor @Test func timelineViewIsLayerBackedAndAcceptsScenes() {
        let view = TimelineMetalView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        #expect(view.isFlipped)
        #expect(view.layer is CAMetalLayer)
        view.scene = TimelineScene.empty(isDark: true)
        view.setNeedsRedraw()
        #expect(view.scene.isDark)
    }

    @Test func colormapEndpointsMatchControlPoints() {
        for map in SpectrogramSettings.Colormap.allCases {
            let pts = Colormap.points(map)
            let first = Colormap.rgba(map, 0), last = Colormap.rgba(map, 1)
            #expect(SIMD3(first.x, first.y, first.z) == pts[0])
            #expect(SIMD3(last.x, last.y, last.z) == pts[pts.count - 1])
            #expect(Colormap.rgba(map, -3) == first && Colormap.rgba(map, 7) == last)
            #expect(Colormap.lut(map).count == 256)
        }
        #expect(Colormap.rgba(.grayscale, 0) == SIMD4(1, 1, 1, 1))
        #expect(Colormap.rgba(.inverseGrayscale, 1) == SIMD4(1, 1, 1, 1))
        let classic = Colormap.rgba(.colorClassic, 0)
        #expect(abs(classic.x - 0.75) < 1e-6)
    }

    @Test(arguments: [SpectrogramSettings.Colormap.roseus, .viridis, .magma, .sonique, .inverseGrayscale, .grayscale])
    func perceptualColormapsHaveMonotonicLuminance(_ map: SpectrogramSettings.Colormap) {
        let lum = (0...255).map { Colormap.luminance(Colormap.rgba(map, Float($0) / 255)) }
        let increasing = map != .grayscale
        for i in 1..<lum.count {
            if increasing {
                #expect(lum[i] >= lum[i - 1] - 1e-4, "\(map) dips at \(i): \(lum[i - 1]) → \(lum[i])")
            } else {
                #expect(lum[i] <= lum[i - 1] + 1e-4)
            }
        }
        #expect(abs(lum[255] - lum[0]) > 0.5)
    }

    @Test func thumbnailIsAValidPNGOfTheRequestedSize() throws {
        let store = try BlockStore.temporary()
        let l = try store.writeSequence(TestSignal.sine(96_000, freq: 3, amp: 0.9))
        let r = try store.writeSequence(TestSignal.noise(96_000, seed: 3, amp: 0.4))
        var track = Track.audio(name: "A", channels: 2, color: .teal)
        track.clips = [Clip(name: "c", start: 0.5, sampleRate: 48_000, channels: [l, r])]
        var second = Track.audio(name: "B", channels: 1, color: .orange)
        second.clips = [Clip(name: "d", start: 0, sampleRate: 48_000, channels: [l])]
        let project = Project(sampleRate: 48_000, tracks: [track, second])
        for dark in [false, true] {
            let data = try #require(WaveformThumbnail.png(project: project, store: store, size: CGSize(width: 320, height: 120), isDark: dark))
            #expect(Array(data.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let img = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
            #expect(img.width == 320 && img.height == 120)
            // The waveform is drawn: the centre row of the first lane is not the plain background.
            #expect(distinctColors(img) > 3)
        }
        let empty = try #require(WaveformThumbnail.png(project: Project(), store: store, size: CGSize(width: 64, height: 64), isDark: false))
        #expect(empty.count > 8)
    }

    private func distinctColors(_ img: CGImage) -> Int {
        guard let data = img.dataProvider?.data, let p = CFDataGetBytePtr(data) else { return 0 }
        var set = Set<UInt32>()
        let bpr = img.bytesPerRow
        for y in stride(from: 0, to: img.height, by: 4) {
            for x in stride(from: 0, to: img.width, by: 4) {
                let o = y * bpr + x * 4
                set.insert(UInt32(p[o]) << 16 | UInt32(p[o + 1]) << 8 | UInt32(p[o + 2]))
            }
        }
        return set.count
    }
}
