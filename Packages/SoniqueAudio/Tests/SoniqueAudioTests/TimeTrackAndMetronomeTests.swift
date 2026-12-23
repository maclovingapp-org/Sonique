import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueAudio

@Suite struct TimeTrackTests {
    func zeroCrossings(_ x: ArraySlice<Float>) -> Int {
        zip(x.dropLast(), x.dropFirst()).filter { $0.0 < 0 && $0.1 >= 0 }.count
    }

    @Test func mappingIntegratesTheSpeedEnvelope() {
        let constant = Envelope(points: [], defaultValue: 200, interpolation: .linear, minValue: 10, maxValue: 1_000)
        #expect(abs(TimeTrackMap.outputDuration(from: 0, to: 4, envelope: constant) - 2) < 1e-9)
        // Linear 100 % → 200 % over one second: ∫ dt / (1 + t) = ln 2.
        let ramp = Envelope(points: [EnvelopePoint(time: 0, value: 100), EnvelopePoint(time: 1, value: 200)], interpolation: .linear, minValue: 10, maxValue: 1_000)
        #expect(abs(TimeTrackMap.outputDuration(from: 0, to: 1, envelope: ramp) - log(2)) < 1e-6)
        let back = TimeTrackMap.timelineTime(afterOutput: log(2), from: 0, envelope: ramp)
        #expect(abs(back - 1) < 1e-3)
        #expect(TimeTrackMap.outputDuration(from: 0, to: 3, envelope: nil, playSpeed: 1.5) == 2)
    }

    @Test func mixdownAppliesTheTimeTrack() throws {
        let store = try Fixture.store()
        let tone = Fixture.sine(300, count: 96_000, amplitude: 0.5)
        var time = Track.time()
        time.timeEnvelope = Envelope(points: [], defaultValue: 200, interpolation: .logarithmic, minValue: 10, maxValue: 1_000)
        let project = Fixture.project([Fixture.track("S", channels: 2, clips: [try Fixture.clip([tone, tone], start: 0, store: store)]), time])
        let renderer = MixdownRenderer(project: project, store: store, options: MixdownOptions(range: TimeRange(0, 2)), effectFactory: TestEffects.factory)
        #expect(renderer.outputFrameCount == 48_000)
        let out = try renderer.renderAll()
        #expect(out[0].count == 48_000)
        // Twice as fast: 300 Hz plays at 600 Hz.
        #expect(abs(zeroCrossings(out[0][2_000..<42_000]) - 500) <= 2)
        // Ignoring the time track renders at normal speed.
        let flat = try MixdownRenderer(project: project, store: store, options: MixdownOptions(range: TimeRange(0, 2), applyTimeTrack: false), effectFactory: TestEffects.factory).renderAll()
        #expect(flat[0].count == 96_000)
    }

    @Test func liveTimeTrackMatchesMixdown() throws {
        let store = try Fixture.store()
        let tone = Fixture.sine(250, count: 96_000, amplitude: 0.5)
        var time = Track.time()
        time.timeEnvelope = Envelope(points: [EnvelopePoint(time: 0, value: 80), EnvelopePoint(time: 2, value: 150)], interpolation: .linear, minValue: 10, maxValue: 1_000)
        let project = Fixture.project([Fixture.track("S", channels: 2, clips: [try Fixture.clip([tone, tone], start: 0, store: store)]), time])
        let mix = try MixdownRenderer(project: project, store: store, options: MixdownOptions(range: TimeRange(0, 2)), effectFactory: TestEffects.factory).renderAll()
        let (core, builder) = Fixture.core()
        Fixture.publish(project, store: store, on: core, builder: builder)
        Fixture.play(core, from: 0, to: 96_000)
        let live = Fixture.render(core, frames: 20_000, block: 300)
        #expect(Array(mix[0].prefix(20_000)) == live[0])
    }
}

@Suite struct MetronomeTests {
    func onsets(_ x: [Float]) -> [Int] {
        var out = [Int]()
        var silentRun = 1_000
        for (i, v) in x.enumerated() {
            if v != 0 {
                if silentRun > 200 { out.append(i) }
                silentRun = 0
            } else {
                silentRun += 1
            }
        }
        return out
    }

    func silentProject(tempo: Double) -> Project {
        var p = Fixture.project([Fixture.track("Empty")])
        p.tempo = tempo
        return p
    }

    @Test func clicksLandOnBeatsWithAccentedDownbeats() throws {
        let store = try Fixture.store()
        let (core, builder) = Fixture.core()
        Fixture.publish(silentProject(tempo: 120), store: store, on: core, builder: builder)
        core.metronomeEnabled.store(true)
        core.metronomeGain.store(1)
        var cmd = EngineCommand(.play)
        // Start after beat 0's click has decayed so every onset is a full click.
        cmd.plan = PlayPlan([PlaySegment(start: 2_000, end: .max)], loop: false, stopAtProjectEnd: false)
        cmd.recordStart = 2_000
        core.commands.push(cmd)
        let out = Fixture.render(core, frames: 200_000, block: 441)[0]
        let expected = Metronome.onsets(from: 2_000, to: 202_000, sampleRate: Fixture.rate, secondsPerBeat: 0.5, beatsPerBar: 4)
        #expect(onsets(out) == expected.map { Int($0.sample) - 2_000 })
        #expect(expected.map(\.sample) == [24_000, 48_000, 72_000, 96_000, 120_000, 144_000, 168_000, 192_000])
        // Beat 4 (sample 96 000) starts a bar: louder accent click.
        let accent = out[96_000 - 2_000], normal = out[72_000 - 2_000]
        #expect(accent > normal)
        #expect(expected[3].accent && !expected[2].accent)
    }

    /// The setting is "Click While Recording": plain playback stays silent, also right after a recording.
    @Test func clickIsSilentDuringPlayback() throws {
        let store = try Fixture.store()
        let (core, builder) = Fixture.core()
        Fixture.publish(silentProject(tempo: 120), store: store, on: core, builder: builder)
        core.metronomeEnabled.store(true)
        core.metronomeGain.store(1)
        var play = EngineCommand(.play)
        play.plan = PlayPlan([PlaySegment(start: 0, end: .max)], loop: false, stopAtProjectEnd: false)
        core.commands.push(play)
        #expect(onsets(Fixture.render(core, frames: 60_000, block: 512)[0]).isEmpty)

        var record = play
        record.recordStart = 0
        core.commands.push(record)
        #expect(!onsets(Fixture.render(core, frames: 60_000, block: 512)[0]).isEmpty)

        core.commands.push(EngineCommand(.stop))
        _ = Fixture.render(core, frames: 12_000, block: 512)
        core.commands.push(play)
        #expect(onsets(Fixture.render(core, frames: 60_000, block: 512)[0]).isEmpty)
    }

    @Test func countInClicksAnchorOnTheRecordStart() throws {
        let store = try Fixture.store()
        let (core, builder) = Fixture.core()
        Fixture.publish(silentProject(tempo: 120), store: store, on: core, builder: builder)
        core.metronomeEnabled.store(true)
        core.metronomeGain.store(1)
        var cmd = EngineCommand(.play)
        // Record at 1.01 s with a 2-beat count-in: transport starts at 0.01 s.
        cmd.plan = PlayPlan([PlaySegment(start: 480, end: .max)], loop: false, stopAtProjectEnd: false)
        cmd.recordStart = 48_480
        cmd.countInBeats = 2
        core.commands.push(cmd)
        let first = Fixture.render(core, frames: 12_000, block: 512)[0]
        #expect(core.countdown.load(ordering: .relaxed) == 2)
        let rest = Fixture.render(core, frames: 60_000, block: 512)[0]
        let all = first + rest
        // Count-in at record start − 2 beats and − 1 beat, then the bar grid (beat 2 at 48 000 is
        // before the record start, beat 3 at 72 000 after it).
        #expect(onsets(all) == [0, 24_000, 71_520])
        #expect(all[0] > all[24_000])
        #expect(core.countdown.load(ordering: .relaxed) == 0)
    }
}
