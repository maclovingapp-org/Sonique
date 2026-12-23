import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueAudio

struct WorkflowRenderTests {
    func impulseProject(store: BlockStore) throws -> Project {
        var signal = [Float](repeating: 0, count: 9_600)
        signal[9_000] = 0.5
        var track = Fixture.track("Echo", channels: 2, clips: [try Fixture.clip([signal, signal], start: 0, store: store)])
        track.effects = [EffectInstance(effectID: "sonique.echo", parameters: EffectParameters(["delay": .number(0.1), "decay": .number(0.5)]))]
        return Fixture.project([track])
    }

    @Test func playbackAndFullMixdownKeepTheSameAudibleDecay() throws {
        let store = try Fixture.store()
        let project = try impulseProject(store: store)
        var options = MixdownOptions()
        options.includeEffectTails = true
        let renderer = MixdownRenderer(project: project, store: store, options: options)
        let frames = Int(renderer.outputFrameCount)
        let mix = try renderer.renderAll()
        let (core, builder) = Fixture.core(factory: RealtimeEffects.registryFactory)
        let snapshot = Fixture.publish(project, store: store, on: core, builder: builder)
        Fixture.play(core, from: 0)
        let live = Fixture.render(core, frames: frames)
        #expect(frames > 14_000 && frames == mix[0].count)
        #expect(snapshot.projectEnd == Int64(frames))
        #expect(mix == live)
        #expect(abs(mix[0][13_800]) > 0.1)
        #expect(try renderer.renderAll() == mix, "A second render starts with fresh effect state")
    }

    @Test func bypassedAndMutedEffectsDoNotExtendTheExport() throws {
        let store = try Fixture.store()
        var project = try impulseProject(store: store)
        let builder = SnapshotBuilder(factory: RealtimeEffects.registryFactory)
        let tail = builder.build(project: project, store: store, options: SnapshotOptions()).effectTailFrames
        #expect(tail > 0)
        project.masterEffects = project.tracks[0].effects.map { EffectInstance(effectID: $0.effectID, parameters: $0.parameters) }
        #expect(builder.build(project: project, store: store, options: SnapshotOptions()).effectTailFrames == tail * 2)
        project.masterEffects = []
        project.tracks[0].effects[0].wetDry = 0
        #expect(builder.build(project: project, store: store, options: SnapshotOptions()).effectTailFrames == 0)
        project.tracks[0].effects[0].wetDry = 1
        project.tracks[0].isMuted = true
        #expect(builder.build(project: project, store: store, options: SnapshotOptions()).effectTailFrames == 0)
    }

    @Test func decayFollowsTheSameTimeTrackAsItsSource() throws {
        let store = try Fixture.store()
        var project = try impulseProject(store: store)
        var options = MixdownOptions()
        options.includeEffectTails = true
        let normal = MixdownRenderer(project: project, store: store, options: options).outputFrameCount
        var time = Track.time()
        time.timeEnvelope = Envelope(points: [], defaultValue: 200, minValue: 10, maxValue: 1_000)
        project.tracks.append(time)
        let renderer = MixdownRenderer(project: project, store: store, options: options)
        #expect(abs(renderer.outputFrameCount * 2 - normal) <= 1)
        #expect(try renderer.renderAll()[0].count == Int(renderer.outputFrameCount))
    }

    @Test(arguments: [0, 1, 2]) func mixdownPreparesUncachedClipProcessing(mode: Int) throws {
        let store = try Fixture.store()
        let signal = Fixture.sine(440, count: 24_000)
        var clip = try Fixture.clip([signal, signal], start: 0, store: store)
        switch mode {
        case 0: clip.sampleRate = 44_100
        case 1: clip.speed = 2
        default: clip.pitchCents = 400
        }
        let uncached = Fixture.project([Fixture.track("Edited", channels: 2, clips: [clip])])
        clip.renderCache = try ClipRenderer.render(clip, projectRate: Fixture.rate, store: store)
        let prepared = Fixture.project([Fixture.track("Edited", channels: 2, clips: [clip])])
        let expected = try MixdownRenderer(project: prepared, store: store).renderAll()
        let actual = try MixdownRenderer(project: uncached, store: store).renderAll()
        #expect(Fixture.maxAbsDifference(actual[0], expected[0]) < 0.000001,
                "Export immediately after import, speed, or pitch editing must include pending processing")
    }
}
