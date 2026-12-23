import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueAudio

@Suite struct MixMathTests {
    @Test func constantPowerPanLaw() {
        let c = MixMath.constantPower(pan: 0)
        #expect(abs(c.left - 0.5.squareRoot()) < 1e-12)
        #expect(abs(c.right - 0.5.squareRoot()) < 1e-12)
        // −3.0103 dB at centre.
        #expect(abs(20 * log10(c.left) + 3.0103) < 1e-3)
        let l = MixMath.constantPower(pan: -1)
        #expect(abs(l.left - 1) < 1e-12 && abs(l.right) < 1e-12)
        let r = MixMath.constantPower(pan: 1)
        #expect(abs(r.left) < 1e-12 && abs(r.right - 1) < 1e-12)
        for p in stride(from: -1.0, through: 1.0, by: 0.05) {
            let g = MixMath.constantPower(pan: p)
            #expect(abs(g.left * g.left + g.right * g.right - 1) < 1e-12)
        }
        let half = MixMath.constantPower(pan: 0.5)
        #expect(abs(half.left - cos(3 * Double.pi / 8)) < 1e-12)
        #expect(abs(half.right - sin(3 * Double.pi / 8)) < 1e-12)
    }

    @Test func stereoBalanceKeepsCentreAtUnity() {
        let c = MixMath.balance(pan: 0)
        #expect(abs(c.left - 1) < 1e-12 && abs(c.right - 1) < 1e-12)
        let r = MixMath.balance(pan: 1)
        #expect(abs(r.left) < 1e-12 && abs(r.right - 1) < 1e-12)
        let l = MixMath.balance(pan: -0.5)
        #expect(abs(l.left - 1) < 1e-12)
        #expect(abs(l.right - 2.0.squareRoot() * sin(Double.pi / 8)) < 1e-12)
    }

    @Test func foldDownDropsLFEAndFoldsCentre() {
        let m = MixMath.foldDown(channelCount: 6)
        #expect(m.count == 6)
        #expect(m[3].left == 0 && m[3].right == 0)
        #expect(abs(m[2].left - 0.5.squareRoot()) < 1e-12 && abs(m[2].right - 0.5.squareRoot()) < 1e-12)
        #expect(m[4].right == 0 && m[5].left == 0)
        #expect(MixMath.foldDown(channelCount: 8).count == 8)
    }

    @Test func soloModes() {
        var a = Track.audio(name: "A", channels: 1)
        var b = Track.audio(name: "B", channels: 1)
        var c = Track.audio(name: "C", channels: 1)
        #expect(MixMath.audibleTracks([a, b, c], soloMode: .additive) == [a.id, b.id, c.id])
        a.isSoloed = true
        c.isSoloed = true
        #expect(MixMath.audibleTracks([a, b, c], soloMode: .additive) == [a.id, c.id])
        #expect(MixMath.audibleTracks([a, b, c], soloMode: .exclusive) == [a.id])
        a.isMuted = true
        #expect(MixMath.audibleTracks([a, b, c], soloMode: .additive) == [c.id])
        b.isMuted = true
        a.isSoloed = false
        c.isSoloed = false
        #expect(MixMath.audibleTracks([a, b, c], soloMode: .additive) == [c.id])
    }

    /// DC tracks make every mixer gain directly observable in the output.
    @Test func renderedGainPanAndSolo() throws {
        let store = try Fixture.store()
        let n = 4_800
        var t1 = Fixture.track("1", clips: [try Fixture.clip([Fixture.constant(0.1, count: n)], start: 0, store: store)])
        let t2 = Fixture.track("2", clips: [try Fixture.clip([Fixture.constant(0.2, count: n)], start: 0, store: store)])
        let t3 = Fixture.track("3", clips: [try Fixture.clip([Fixture.constant(0.4, count: n)], start: 0, store: store)])
        t1.gainDB = -6
        t1.pan = 0.5
        var project = Fixture.project([t1, t2, t3])

        func level(_ p: Project, mode: SoloMode = .additive) -> (Float, Float) {
            let (core, builder) = Fixture.core()
            var o = SnapshotOptions()
            o.soloMode = mode
            Fixture.publish(p, store: store, on: core, builder: builder, options: o)
            Fixture.play(core, from: 0)
            let out = Fixture.render(core, frames: 1_024)
            return (out[0][500], out[1][500])
        }

        let g1 = MixMath.constantPower(pan: 0.5)
        let lin = Decibels.toLinear(-6.0)
        let centre = Float(0.5.squareRoot())
        let all = level(project)
        let expectedL = Float(0.1) * Float(g1.left * lin) + Float(0.2) * centre + Float(0.4) * centre
        #expect(abs(all.0 - expectedL) < 1e-6)
        let expectedR = Float(0.1) * Float(g1.right * lin) + Float(0.2) * centre + Float(0.4) * centre
        #expect(abs(all.1 - expectedR) < 1e-6)

        project.tracks[1].isSoloed = true
        project.tracks[2].isSoloed = true
        let additive = level(project)
        #expect(abs(additive.0 - Float(0.6) * centre) < 1e-6)
        let exclusive = level(project, mode: .exclusive)
        #expect(abs(exclusive.0 - Float(0.2) * centre) < 1e-6)
        project.tracks[1].isMuted = true
        let muted = level(project)
        #expect(abs(muted.0 - Float(0.4) * centre) < 1e-6)

        project.tracks[1].isSoloed = false
        project.tracks[2].isSoloed = false
        project.tracks[1].isMuted = false
        project.masterGainDB = -12
        let master = level(project)
        #expect(abs(master.0 - expectedL * Float(Decibels.toLinear(-12.0))) < 1e-6)
    }

    @Test func stereoTrackPanUsesBalance() throws {
        let store = try Fixture.store()
        var t = Fixture.track("S", channels: 2, clips: [try Fixture.clip([Fixture.constant(0.3, count: 2_000), Fixture.constant(0.6, count: 2_000)], start: 0, store: store)])
        t.pan = -0.5
        let (core, builder) = Fixture.core()
        Fixture.publish(Fixture.project([t]), store: store, on: core, builder: builder)
        Fixture.play(core, from: 0)
        let out = Fixture.render(core, frames: 1_000)
        let b = MixMath.balance(pan: -0.5)
        #expect(abs(out[0][10] - 0.3 * Float(b.left)) < 1e-6)
        #expect(abs(out[1][10] - 0.6 * Float(b.right)) < 1e-6)
    }
}
