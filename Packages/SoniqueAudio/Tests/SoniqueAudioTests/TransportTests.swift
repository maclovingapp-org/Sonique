import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueAudio

@Suite struct TransportTests {
    /// A stereo track whose sample `i` has the value `i / scale`, so positions are readable.
    static func indexProject(frames: Int = 96_000, store: BlockStore) throws -> (Project, [Float]) {
        let data = (0..<frames).map { Float($0) / 100_000 }
        let track = Fixture.track("I", channels: 2, clips: [try Fixture.clip([data, data], start: 0, store: store)])
        return (Fixture.project([track]), data)
    }

    func core(_ project: Project, store: BlockStore) -> EngineCore {
        let (core, builder) = Fixture.core()
        Fixture.publish(project, store: store, on: core, builder: builder)
        return core
    }

    @Test func cutPreviewSkipsTheSelection() throws {
        let store = try Fixture.store()
        let (project, data) = try TransportTests.indexProject(store: store)
        let core = core(project, store: store)
        var cmd = EngineCommand(.play)
        cmd.plan = PlayPlan([PlaySegment(start: 10_000, end: 20_000), PlaySegment(start: 30_000, end: 35_000)], loop: false, stopAtProjectEnd: false)
        core.commands.push(cmd)
        let out = Fixture.render(core, frames: 20_000, block: 333)[0]
        for k in stride(from: 0, to: 10_000, by: 97) { #expect(out[k] == data[10_000 + k]) }
        for k in stride(from: 0, to: 5_000, by: 89) { #expect(out[10_000 + k] == data[30_000 + k]) }
        #expect(out[15_000] == 0)
        #expect(core.transportPhase == .stopped)
        #expect(core.endedCount.load(ordering: .relaxed) == 1)
    }

    @Test func loopWrapsSampleAccurately() throws {
        let store = try Fixture.store()
        let (project, data) = try TransportTests.indexProject(store: store)
        let core = core(project, store: store)
        Fixture.play(core, from: 1_000, to: 1_700, loop: true)
        let out = Fixture.render(core, frames: 3_000, block: 256)[0]
        for k in 0..<3_000 { #expect(out[k] == data[1_000 + k % 700]) }
        #expect(core.transportPhase == .playing)
    }

    @Test func playToEndStopsAutomatically() throws {
        let store = try Fixture.store()
        let (project, data) = try TransportTests.indexProject(frames: 10_000, store: store)
        let core = core(project, store: store)
        Fixture.play(core, from: 9_000)
        let out = Fixture.render(core, frames: 2_048, block: 512)[0]
        #expect(out[999] == data[9_999])
        #expect(out[1_000] == 0)
        #expect(core.transportPhase == .stopped)
        #expect(core.endedCount.load(ordering: .relaxed) == 1)
    }

    @Test func pauseHoldsPositionAndSeekJumps() throws {
        let store = try Fixture.store()
        let (project, data) = try TransportTests.indexProject(store: store)
        let core = core(project, store: store)
        Fixture.play(core, from: 0)
        _ = Fixture.render(core, frames: 1_000, block: 500)
        core.commands.push(EngineCommand(.pause))
        let paused = Fixture.render(core, frames: 500, block: 500)[0]
        #expect(paused.allSatisfy { $0 == 0 })
        core.commands.push(EngineCommand(.resume))
        var resumed = Fixture.render(core, frames: 500, block: 500)[0]
        #expect(resumed[0] == data[1_000])
        var seek = EngineCommand(.seek)
        seek.sample = 50_000
        core.commands.push(seek)
        resumed = Fixture.render(core, frames: 500, block: 500)[0]
        #expect(resumed[0] == data[50_000])
        // The playhead is published sample-accurately for the start of each buffer.
        #expect(core.playhead.read().sample == 50_000)
    }

    @Test func playAtSpeedDoublesPitchAndHalvesDuration() throws {
        let store = try Fixture.store()
        let tone = Fixture.sine(300, count: 96_000, amplitude: 0.5)
        let track = Fixture.track("S", channels: 2, clips: [try Fixture.clip([tone, tone], start: 0, store: store)])
        let core = core(Fixture.project([track]), store: store)
        Fixture.play(core, from: 0, speed: 2)
        let out = Fixture.render(core, frames: 48_000, block: 512)[0]
        // 1 s of output covers the whole 2 s clip at 600 Hz.
        let crossings = zip(out[1_000..<41_000], out[1_001..<41_001]).filter { $0.0 < 0 && $0.1 >= 0 }.count
        #expect(abs(crossings - 500) <= 2)
        #expect(abs(core.playhead.read().samplesPerSecond - 2 * Fixture.rate) < 1e-6)
    }

    @Test func scrubbingBackwardsMovesThePlayheadBackwards() throws {
        let store = try Fixture.store()
        let tone = Fixture.sine(200, count: 96_000, amplitude: 0.5)
        let track = Fixture.track("S", channels: 2, clips: [try Fixture.clip([tone, tone], start: 0, store: store)])
        let core = core(Fixture.project([track]), store: store)
        var start = EngineCommand(.scrubStart)
        start.sample = 60_000
        start.value = -1
        core.commands.push(start)
        let out = Fixture.render(core, frames: 9_600, block: 480)[0]
        #expect(VectorOps.peak(out, out.count) > 0.3)
        let head = core.playhead.read()
        #expect(head.sample < 52_000 && head.sample > 49_000)
        #expect(head.samplesPerSecond < 0)
        core.commands.push(EngineCommand(.scrubStop))
        _ = Fixture.render(core, frames: 480)
        #expect(core.transportPhase == .stopped)
    }

    @Test func transportRunsRespectSegments() {
        var t = TransportRT()
        t.start(PlayPlan([PlaySegment(start: 0, end: 100), PlaySegment(start: 500, end: 550)], loop: false, stopAtProjectEnd: false))
        #expect(t.nextRun(maxFrames: 64, projectEnd: 1_000)?.count == 64)
        t.advance(64)
        #expect(t.nextRun(maxFrames: 64, projectEnd: 1_000)?.count == 36)
        t.advance(36)
        let r = t.nextRun(maxFrames: 64, projectEnd: 1_000)
        #expect(r?.start == 500 && r?.count == 50)
        t.advance(50)
        #expect(t.nextRun(maxFrames: 64, projectEnd: 1_000) == nil)
        #expect(t.ended)
    }

    /// Regression: an open-ended segment (end = Int64.max) with a position before zero (seek before
    /// the start, latency pre-roll) used to overflow `end - position` on the render thread and crash.
    @Test func openEndedSegmentBeforeZeroDoesNotOverflow() {
        var t = TransportRT()
        t.start(PlayPlan([PlaySegment(start: 0, end: .max)], loop: false, stopAtProjectEnd: false))
        t.seek(to: -4_800)
        let r = t.nextRun(maxFrames: 512, projectEnd: 48_000)
        #expect(r?.start == -4_800 && r?.count == 512)
        t.seek(to: Int64.min)
        #expect(t.nextRun(maxFrames: 256, projectEnd: 48_000)?.count == 256)
    }

    /// Loop playback that starts inside the loop: from the playhead to the loop's end once, then the whole
    /// loop again and again (UX rebuild §1.3).
    @Test func loopStartingInsideTheRegionReturnsToTheRegionStart() {
        var t = TransportRT()
        var plan = PlayPlan([PlaySegment(start: 700, end: 1_000), PlaySegment(start: 500, end: 1_000)], loop: true, stopAtProjectEnd: false)
        plan.loopFrom = 1
        t.start(plan)
        #expect(t.nextRun(maxFrames: 512, projectEnd: 5_000)?.start == 700)
        t.advance(300)
        #expect(t.nextRun(maxFrames: 512, projectEnd: 5_000)?.start == 500)
        t.advance(500)
        #expect(t.nextRun(maxFrames: 512, projectEnd: 5_000)?.start == 500, "Loops the whole region, not the lead-in")
        #expect(!t.ended)
    }
}
