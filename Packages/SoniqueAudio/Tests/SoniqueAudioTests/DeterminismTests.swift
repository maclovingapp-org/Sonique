import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueAudio

@Suite struct DeterminismTests {
    /// Several tracks with envelopes, fades, crossfades, pan and RT effects.
    static func richProject(store: BlockStore, tracks: Int = 6, seconds: Double = 2) throws -> Project {
        var list = [Track]()
        let n = Int(seconds * Fixture.rate)
        for i in 0..<tracks {
            let channels = i % 2 == 0 ? 1 : 2
            let data = (0..<channels).map { c in Fixture.sine(110 * Double(i + 1) + Double(c) * 3, count: n / 2, amplitude: 0.3) }
            var a = try Fixture.clip(data, start: 0.01 * Double(i), store: store)
            a.envelope = Envelope(points: [EnvelopePoint(time: 0.1, value: 0.3), EnvelopePoint(time: 0.7, value: 1.2, curve: 0.3)])
            a.fadeIn = Fade(length: 0.05, shape: .sCurve)
            var b = try Fixture.clip(data, start: 0.8 + 0.01 * Double(i), store: store)
            b.fadeOut = Fade(length: 0.2, shape: .exponential)
            var t = Fixture.track("T\(i)", channels: channels, clips: [a, b])
            t.pan = Double(i) / Double(tracks) - 0.5
            t.gainDB = -Double(i)
            t.effects = [TestEffects.lowpass(800 + 300 * Double(i)), TestEffects.gain(-1.5, wet: i % 3 == 0 ? 0.6 : 1)]
            list.append(t)
        }
        var p = Fixture.project(list)
        p.masterEffects = [TestEffects.lowpass(6_000)]
        p.masterGainDB = -2
        return p
    }

    func renderLive(_ project: Project, store: BlockStore, frames: Int, block: Int) -> [[Float]] {
        let (core, builder) = Fixture.core()
        Fixture.publish(project, store: store, on: core, builder: builder)
        // An explicit end so effect tails past the last clip are rendered (as in the mixdown).
        Fixture.play(core, from: 0, to: Int64(frames))
        return Fixture.render(core, frames: frames, block: block)
    }

    @Test func sameSnapshotIsBitIdenticalAcrossRunsAndBlockSizes() throws {
        let store = try Fixture.store()
        let project = try DeterminismTests.richProject(store: store)
        let frames = 96_000
        let reference = renderLive(project, store: store, frames: frames, block: 512)
        #expect(VectorOps.peak(reference[0], frames) > 0.01)
        #expect(renderLive(project, store: store, frames: frames, block: 512) == reference)
        for block in [64, 100, 333, 1_024, 4_096] {
            let other = renderLive(project, store: store, frames: frames, block: block)
            let firstDiff = (0..<frames).first { other[0][$0] != reference[0][$0] || other[1][$0] != reference[1][$0] }
            #expect(other == reference, "block size \(block) differs at \(String(describing: firstDiff)) maxdiff \(Fixture.maxAbsDifference(other[0], reference[0]))")
        }
    }

    @Test func mixdownEqualsCallbackOutput() throws {
        let store = try Fixture.store()
        let project = try DeterminismTests.richProject(store: store)
        let live = renderLive(project, store: store, frames: 96_000, block: 256)
        let mix = try MixdownRenderer(project: project, store: store, options: MixdownOptions(range: TimeRange(0, 2), chunkFrames: 10_000), effectFactory: TestEffects.factory).renderAll()
        #expect(mix[0].count == 96_000)
        #expect(mix[0] == live[0])
        #expect(mix[1] == live[1])
    }

    @Test func pluginDelayCompensationAlignsTracks() throws {
        let store = try Fixture.store()
        var impulse = [Float](repeating: 0, count: 4_800)
        impulse[1_000] = 1
        var a = Fixture.track("A", clips: [try Fixture.clip([impulse], start: 0, store: store)])
        a.effects = [TestEffects.delay(300)]
        var b = Fixture.track("B", clips: [try Fixture.clip([impulse], start: 0, store: store)])
        b.effects = [TestEffects.delay(100)]
        let c = Fixture.track("C", clips: [try Fixture.clip([impulse], start: 0, store: store)])
        let project = Fixture.project([a, b, c])
        let (core, builder) = Fixture.core()
        let snap = Fixture.publish(project, store: store, on: core, builder: builder)
        #expect(snap.totalLatency == 300)
        Fixture.play(core, from: 0)
        let out = Fixture.render(core, frames: 4_800)
        let centre = Float(0.5.squareRoot())
        // All three impulses land together, 300 frames late.
        #expect(abs(out[0][1_300] - 3 * centre) < 1e-6)
        #expect(out[0][1_000] == 0 && out[0][1_100] == 0)
        // The mixdown removes the latency again.
        let mix = try MixdownRenderer(project: project, store: store, options: MixdownOptions(range: TimeRange(0, 0.1)), effectFactory: TestEffects.factory).renderAll()
        #expect(abs(mix[0][1_000] - 3 * centre) < 1e-6)
    }

    @Test func latentEffectWetDryKeepsDryAligned() throws {
        let store = try Fixture.store()
        var impulse = [Float](repeating: 0, count: 2_000)
        impulse[100] = 1
        var t = Fixture.track("A", channels: 2, clips: [try Fixture.clip([impulse, impulse], start: 0, store: store)])
        t.effects = [TestEffects.delay(50, wet: 0.25)]
        let (core, builder) = Fixture.core()
        Fixture.publish(Fixture.project([t]), store: store, on: core, builder: builder)
        Fixture.play(core, from: 0)
        let out = Fixture.render(core, frames: 1_000)
        // Wet (delayed 50) and dry (delayed 50 to match) coincide: 0.25 + 0.75.
        #expect(abs(out[0][150] - 1) < 1e-6)
        #expect(out[0][100] == 0)
    }

    @Test func processorsAreReusedAcrossRebuilds() throws {
        let store = try Fixture.store()
        var project = try DeterminismTests.richProject(store: store, tracks: 2, seconds: 0.2)
        let (factory, created) = TestEffects.counting()
        let builder = SnapshotBuilder(factory: factory)
        let s1 = builder.build(project: project, store: store, options: SnapshotOptions())
        project.tracks[0].effects[0].parameters.set("frequency", 2_500)
        project.tracks[1].gainDB = -20
        let s2 = builder.build(project: project, store: store, options: SnapshotOptions())
        // 2 tracks × 2 effects + 1 master effect, created once.
        #expect(created() == 5)
        #expect(s1.rt.pointee.tracks[0].effects[0].processor === s2.rt.pointee.tracks[0].effects[0].processor)
        project.tracks[0].effects[0] = TestEffects.gain(-3)
        let s3 = builder.build(project: project, store: store, options: SnapshotOptions())
        #expect(s3.rt.pointee.tracks[0].effects[0].processor !== s2.rt.pointee.tracks[0].effects[0].processor)
        withExtendedLifetime((s1, s2, s3)) {}
    }
}
