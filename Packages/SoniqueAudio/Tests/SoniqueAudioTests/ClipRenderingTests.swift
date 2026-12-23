import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueAudio

@Suite struct ClipRenderingTests {
    let rate = Fixture.rate

    /// Renders a single stereo track (centre balance = unity) and returns the left channel.
    func renderLeft(_ clips: [Clip], frames: Int, store: BlockStore, block: Int = 512) -> [Float] {
        let track = Fixture.track("T", channels: 2, clips: clips)
        let (core, builder) = Fixture.core()
        Fixture.publish(Fixture.project([track]), store: store, on: core, builder: builder)
        Fixture.play(core, from: 0)
        return Fixture.render(core, frames: frames, block: block)[0]
    }

    @Test func envelopeAndFadesMatchClipGain() throws {
        let store = try Fixture.store()
        let n = 48_000
        var clip = try Fixture.clip([Fixture.constant(1, count: n), Fixture.constant(1, count: n)], start: 0.1, store: store)
        clip.gainDB = -3
        clip.envelope = Envelope(points: [
            EnvelopePoint(time: 0.2, value: 0.5),
            EnvelopePoint(time: 0.5, value: 1.5, curve: 0.6),
            EnvelopePoint(time: 0.8, value: 0.25, curve: -0.4),
        ])
        clip.fadeIn = Fade(length: 0.15, shape: .sCurve)
        clip.fadeOut = Fade(length: 0.2, shape: .logarithmic)
        let out = renderLeft([clip], frames: 60_000, store: store)
        var worst: Float = 0
        for i in 0..<60_000 {
            let t = Double(i) / rate
            let expected = clip.contains(t) ? Float(clip.gain(at: t)) : 0
            worst = max(worst, abs(out[i] - expected))
        }
        #expect(worst == 0)
    }

    @Test func logarithmicEnvelopeAndFadeShapes() throws {
        let store = try Fixture.store()
        var clip = try Fixture.clip([Fixture.constant(0.8, count: 24_000), Fixture.constant(0.8, count: 24_000)], start: 0, store: store)
        clip.envelope = Envelope(points: [EnvelopePoint(time: 0, value: 0.1), EnvelopePoint(time: 0.5, value: 1.8)], interpolation: .logarithmic)
        clip.fadeIn = Fade(length: 0.05, shape: .exponential)
        clip.fadeOut = Fade(length: 0.1, shape: .cosine)
        let out = renderLeft([clip], frames: 24_000, store: store)
        for i in stride(from: 0, to: 24_000, by: 7) {
            let expected = Float(0.8) * Float(clip.gain(at: Double(i) / rate))
            #expect(abs(out[i] - expected) < 1e-6)
        }
    }

    @Test func overlapTopmostWins() throws {
        let store = try Fixture.store()
        let a = try Fixture.clip([Fixture.constant(0.25, count: 48_000), Fixture.constant(0.25, count: 48_000)], start: 0, store: store)
        var b = try Fixture.clip([Fixture.constant(0.5, count: 48_000), Fixture.constant(0.5, count: 48_000)], start: 0.5, store: store)
        b.crossfadeOverlaps = false
        let out = renderLeft([a, b], frames: 80_000, store: store)
        #expect(out[10] == 0.25)
        #expect(out[23_999] == 0.25)
        #expect(out[24_000] == 0.5)
        #expect(out[47_999] == 0.5)
        #expect(out[60_000] == 0.5)
        #expect(out[72_000] == 0)
    }

    @Test func overlapEqualPowerCrossfade() throws {
        let store = try Fixture.store()
        let a = try Fixture.clip([Fixture.constant(0.25, count: 48_000), Fixture.constant(0.25, count: 48_000)], start: 0, store: store)
        var b = try Fixture.clip([Fixture.constant(0.5, count: 48_000), Fixture.constant(0.5, count: 48_000)], start: 0.5, store: store)
        b.crossfadeOverlaps = true
        let out = renderLeft([a, b], frames: 80_000, store: store)
        let o0 = 24_000, o1 = 48_000
        for i in stride(from: o0, to: o1, by: 97) {
            let x = Double(i - o0) / Double(o1 - o0)
            let g = MixMath.equalPowerCrossfade(x)
            let expected = Float(0.25) * Float(g.fadingOut) + Float(0.5) * Float(g.fadingIn)
            #expect(abs(out[i] - expected) < 1e-6)
        }
        #expect(out[o0 - 1] == 0.25)
        #expect(out[o1] == 0.5)
    }

    @Test func containedClipIsTopmostEvenWithCrossfade() throws {
        let store = try Fixture.store()
        let a = try Fixture.clip([Fixture.constant(0.25, count: 48_000), Fixture.constant(0.25, count: 48_000)], start: 0, store: store)
        let b = try Fixture.clip([Fixture.constant(0.5, count: 4_800), Fixture.constant(0.5, count: 4_800)], start: 0.25, store: store)
        let out = renderLeft([a, b], frames: 48_000, store: store)
        #expect(out[12_000] == 0.5)
        #expect(out[16_799] == 0.5)
        #expect(out[16_800] == 0.25)
    }

    @Test func overlapResolverRegions() {
        let r = OverlapResolver.resolve([
            .init(start: 0, end: 100, crossfade: true),
            .init(start: 50, end: 150, crossfade: false),
            .init(start: 120, end: 200, crossfade: true),
        ])
        // Clip 0 hidden from 50 (clip 1 has no crossfade); clip 1 crossfades into clip 2 over 120..<150.
        #expect(r.contains { $0.clip == 0 && $0.start == 0 && $0.end == 50 })
        #expect(r.contains { $0.clip == 1 && $0.start == 50 && $0.end == 120 })
        #expect(r.contains { $0.clip == 1 && $0.start == 120 && $0.end == 150 && $0.rampA.kind == .fadeOut })
        #expect(r.contains { $0.clip == 2 && $0.start == 120 && $0.end == 150 && $0.rampA.kind == .fadeIn })
        #expect(r.contains { $0.clip == 2 && $0.start == 150 && $0.end == 200 })
    }

    @Test func trimmedClipReadsVisibleWindow() throws {
        let store = try Fixture.store()
        let source = Fixture.ramp(20_000)
        var clip = try Fixture.clip([source, source], start: 0, store: store)
        clip.trimStart = 1_000
        clip.trimEnd = 500
        clip.start = 0.1
        let out = renderLeft([clip], frames: 30_000, store: store)
        let s0 = 4_800
        #expect(out[s0 - 1] == 0)
        for k in stride(from: 0, to: 18_500, by: 13) { #expect(out[s0 + k] == source[1_000 + k]) }
        #expect(out[s0 + 18_500] == 0)
    }

    @Test func renderCacheIsUsedWhenValidAndRawOtherwise() throws {
        let store = try Fixture.store()
        let raw = Fixture.ramp(10_000, from: 0, to: 0.5)
        var clip = try Fixture.clip([raw, raw], start: 0.5, store: store)
        clip.speed = 2 // needs a render; duration halves
        clip.trimStart = 2_000
        // Without a cache: raw source at 1× from the clip start, truncated to the clip duration.
        let duration = Int((clip.duration * rate).rounded())
        #expect(duration == 4_000)
        var out = renderLeft([clip], frames: 40_000, store: store)
        let s0 = 24_000
        for k in stride(from: 0, to: duration, by: 11) { #expect(out[s0 + k] == raw[2_000 + k]) }
        #expect(out[s0 + duration] == 0)

        // A valid cache (full-source render at the project rate) is read trim-adjusted.
        let cacheData = Fixture.ramp(5_000, from: -0.5, to: 0)
        let cacheSeq = try store.writeSequence(cacheData)
        clip.renderCache = try Fixture.renderCache(key: clip.renderKey(projectRate: rate), channels: [cacheSeq, cacheSeq], sampleRate: rate)
        #expect(clip.hasValidCache(projectRate: rate))
        out = renderLeft([clip], frames: 40_000, store: store)
        let offset = Int(((clip.start - clip.sourceStart) * rate).rounded())
        #expect(offset == 1_000)
        for k in stride(from: 0, to: duration, by: 11) { #expect(out[s0 + k] == cacheData[offset + k]) }

        // A stale cache (key mismatch) falls back to raw audio.
        clip.renderCache?.key = "stale"
        out = renderLeft([clip], frames: 40_000, store: store)
        #expect(out[s0 + 5] == raw[2_005])
    }

    @Test func monoClipOnStereoTrackFeedsBothChannels() throws {
        let store = try Fixture.store()
        let clip = try Fixture.clip([Fixture.constant(0.5, count: 1_000)], start: 0, store: store)
        let track = Fixture.track("T", channels: 2, clips: [clip])
        let (core, builder) = Fixture.core()
        Fixture.publish(Fixture.project([track]), store: store, on: core, builder: builder)
        Fixture.play(core, from: 0)
        let out = Fixture.render(core, frames: 512)
        #expect(out[0][100] == 0.5 && out[1][100] == 0.5)
    }
}
