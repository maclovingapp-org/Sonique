import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueAudio

@Suite struct RecordingTests {
    /// Feeds `frames` of a per-channel ramp (unique values) through the headless input path.
    static func feed(_ core: InputCore, frames total: Int, block: Int, startValue: Int = 0, sampleTime: inout Double) {
        var done = 0
        while done < total {
            let n = min(block, total - done)
            for c in 0..<core.channelCount {
                for i in 0..<n { core.planar[c][i] = RecordingTests.value(channel: c, frame: startValue + done + i) }
            }
            core.ingest(frames: n, hostTime: 0, sampleTime: sampleTime)
            sampleTime += Double(n)
            done += n
        }
    }

    static func value(channel: Int, frame: Int) -> Float { Float(frame % 100_000) / 200_000 + Float(channel) * 0.5 }

    static func plan(targets: [TakeTarget], rate: Double = Fixture.rate, transportStart: Double = 0, recordStart: Double = 0, shift: Double = 0, flush: Double = 5) -> RecordingPlan {
        RecordingPlan(targets: targets, projectRate: Fixture.rate, transportStart: transportStart, recordStart: recordStart, latencyShift: shift, flushInterval: flush, soundActivation: nil, punch: nil)
    }

    @Test(arguments: [44_100.0, 48_000.0, 96_000.0])
    func captureRingSurvivesAOneSecondWriterStallAt4096Frames(rate: Double) {
        let capture = CaptureControl()
        let core = InputCore(channels: 2, sampleRate: rate, maxFrames: 4_096, capture: capture)
        capture.startNow()
        var t = 0.0
        // 1 s of 4096-frame callbacks (rounded up) with nobody reading.
        let frames = Int((rate / 4_096).rounded(.up)) * 4_096
        RecordingTests.feed(core, frames: frames, block: 4_096, sampleTime: &t)
        #expect(core.overruns.load(ordering: .relaxed) == 0)
        #expect(core.captureRing.availableToRead == frames * 2)
        #expect(core.dropouts.isEmpty)
        #expect(InputCore.captureCapacity(sampleRate: rate, channels: 2, maxFrames: 4_096) >= Int(rate * 2) * 2)
    }

    @Test func writerProducesExactSampleCountsAndChannelMapping() throws {
        let store = try Fixture.store()
        let capture = CaptureControl()
        let core = InputCore(channels: 2, sampleRate: Fixture.rate, maxFrames: 4_096, capture: capture)
        capture.startNow()
        let a = UUID(), b = UUID()
        let targets = [
            TakeTarget(trackID: a, inputChannels: [1, 0], clipName: "A", newTrackName: nil),
            TakeTarget(trackID: b, inputChannels: [1], clipName: "B", newTrackName: "New"),
        ]
        let writer = RecordingWriter(plan: RecordingTests.plan(targets: targets, flush: 0.5), source: CaptureSource(core), store: store)
        writer.start()
        var t = 0.0
        let total = 100_003
        RecordingTests.feed(core, frames: total, block: 512, sampleTime: &t)
        // Blocks are committed every 0.5 s while recording (crash safety).
        let deadline = Date().addingTimeInterval(5)
        while writer.liveRecording().takes[0].sequences[0].length == 0, Date() < deadline { usleep(2_000) }
        #expect(writer.liveRecording().takes[0].sequences[0].length > 0)
        capture.disarm()
        let result = writer.finish()
        #expect(result.clips.count == 1)
        #expect(result.newTracks.count == 1)
        let clip = try #require(result.clips.first?.clip)
        #expect(clip.channels.count == 2)
        #expect(clip.channels.allSatisfy { $0.length == Int64(total) })
        let left = try SequenceReader(store: store, sequence: clip.channels[0]).readAll()
        let right = try SequenceReader(store: store, sequence: clip.channels[1]).readAll()
        for i in stride(from: 0, to: total, by: 997) {
            #expect(left[i] == RecordingTests.value(channel: 1, frame: i))
            #expect(right[i] == RecordingTests.value(channel: 0, frame: i))
        }
        let newTrack = try #require(result.newTracks.first)
        #expect(newTrack.id == b && newTrack.channelCount == 1 && newTrack.clips[0].channels[0].length == Int64(total))
        #expect(result.dropouts.isEmpty)
        #expect(result.recoveryJournal.map { FileManager.default.fileExists(atPath: $0.path) } == true)
    }

    @Test func discontinuityAndOverrunBecomeDropoutsAndKeepSync() throws {
        let store = try Fixture.store()
        let capture = CaptureControl()
        let core = InputCore(channels: 1, sampleRate: Fixture.rate, maxFrames: 4_096, capture: capture)
        capture.startNow()
        let target = TakeTarget(trackID: UUID(), inputChannels: [0], clipName: "R", newTrackName: nil)
        var t = 0.0
        RecordingTests.feed(core, frames: 4_800, block: 480, sampleTime: &t)
        t += 960 // the device skipped 960 frames
        RecordingTests.feed(core, frames: 4_800, block: 480, startValue: 5_760, sampleTime: &t)
        // Overflow the ring while nothing reads it.
        let capacityFrames = core.captureRing.capacity
        RecordingTests.feed(core, frames: capacityFrames, block: 4_096, startValue: 10_560, sampleTime: &t)
        #expect(core.overruns.load(ordering: .relaxed) > 0)
        let fed = 4_800 + 960 + 4_800 + capacityFrames
        let writer = RecordingWriter(plan: RecordingTests.plan(targets: [target], transportStart: 2), source: CaptureSource(core), store: store)
        writer.start()
        capture.disarm()
        let result = writer.finish()
        let clip = try #require(result.clips.first?.clip)
        // Missing audio is filled with silence so everything after it stays in sync.
        #expect(clip.channels[0].length == Int64(fed))
        #expect(result.dropouts.count >= 2)
        #expect(abs(result.dropouts[0].start - (2 + 4_800 / Fixture.rate)) < 1e-9)
        #expect(abs(result.dropouts[0].duration - 960 / Fixture.rate) < 1e-9)
        let samples = try SequenceReader(store: store, sequence: clip.channels[0]).readAll()
        #expect(samples[4_800] == 0 && samples[5_759] == 0)
        #expect(samples[5_760] == RecordingTests.value(channel: 0, frame: 5_760))
        var project = Fixture.project([Fixture.track("R")])
        project.tracks[0].id = target.trackID
        result.apply(to: &project)
        #expect(project.tracks.last?.name == "Recording dropouts")
        #expect(project.tracks.last?.labels.count == result.dropouts.count)
    }

    @Test func latencyCompensationShiftsAndTrims() throws {
        let shift = LatencyCompensation.shift(outputHardware: 0.004, inputHardware: 0.003, measuredRoundTrip: nil, userOffsetMs: 2, pluginLatencyFrames: 480, sampleRate: 48_000)
        #expect(abs(shift - (0.007 + 0.002 + 0.01)) < 1e-12)
        let measured = LatencyCompensation.shift(outputHardware: 0.004, inputHardware: 0.003, measuredRoundTrip: 0.0125, userOffsetMs: -1, pluginLatencyFrames: 0, sampleRate: 48_000)
        #expect(abs(measured - 0.0115) < 1e-12)
        #expect(LatencyCompensation.sourceStart(transportStart: 1, shift: 0.1) == 0.9)
        #expect(LatencyCompensation.trimFrames(recordStart: 1.5, sourceStart: 0.9, sampleRate: 48_000) == 28_800)

        // End to end: pre-roll audio is kept but hidden, and the clip lands at the record point.
        let store = try Fixture.store()
        let capture = CaptureControl()
        let core = InputCore(channels: 1, sampleRate: Fixture.rate, maxFrames: 4_096, capture: capture)
        capture.startNow()
        let target = TakeTarget(trackID: UUID(), inputChannels: [0], clipName: "R", newTrackName: nil)
        let writer = RecordingWriter(plan: RecordingTests.plan(targets: [target], transportStart: 1, recordStart: 1.5, shift: 0.1), source: CaptureSource(core), store: store)
        writer.start()
        var t = 0.0
        RecordingTests.feed(core, frames: 96_000, block: 512, sampleTime: &t)
        capture.disarm()
        let clip = try #require(writer.finish().clips.first?.clip)
        #expect(clip.trimStart == 28_800)
        #expect(abs(clip.start - 1.5) < 1e-12)
        #expect(abs(clip.sourceStart - 0.9) < 1e-12)
        // The sample captured at transport start sounds `shift` earlier on the timeline.
        #expect(abs(clip.timelineTime(ofSample: 0) - 0.9) < 1e-12)
    }

    @Test func deviceRateIsConvertedToProjectRate() throws {
        let store = try Fixture.store()
        let capture = CaptureControl()
        let core = InputCore(channels: 1, sampleRate: 44_100, maxFrames: 4_096, capture: capture)
        capture.startNow()
        let target = TakeTarget(trackID: UUID(), inputChannels: [0], clipName: "R", newTrackName: nil)
        let writer = RecordingWriter(plan: RecordingTests.plan(targets: [target]), source: CaptureSource(core), store: store)
        writer.start()
        var t = 0.0
        RecordingTests.feed(core, frames: 44_100, block: 441, sampleTime: &t)
        capture.disarm()
        let clip = try #require(writer.finish().clips.first?.clip)
        #expect(abs(clip.channels[0].length - 48_000) <= 1)
    }

    @Test func soundActivationGateKeepsOnlyLoudPassages() {
        var gate = SoundActivationGate(RecordingOptions.SoundActivation(thresholdDB: -20, hysteresisDB: 6, holdSeconds: 0.05), sampleRate: 1_000)
        #expect(gate.windowFrames == 10)
        var results = [Bool]()
        results.append(gate.process(level: 0.01, frames: 10))
        results.append(gate.process(level: 0.2, frames: 10))
        // Between the close (−26 dB) and open (−20 dB) thresholds: stays open.
        results.append(gate.process(level: 0.07, frames: 10))
        // Below the close threshold: held for 50 ms, then closes.
        for _ in 0..<6 { results.append(gate.process(level: 0.001, frames: 10)) }
        #expect(results == [false, true, true, true, true, true, true, true, false])
    }

    @Test func punchAndRollReplacesAudioAfterThePunchPoint() throws {
        let store = try Fixture.store()
        var existing = try Fixture.clip([Fixture.constant(0.25, count: 192_000)], start: 0, store: store)
        existing.name = "Old"
        let later = try Fixture.clip([Fixture.constant(0.25, count: 4_800)], start: 5, store: store)
        var project = Fixture.project([Fixture.track("T", clips: [existing, later])])
        let trackID = project.tracks[0].id
        var newClip = try Fixture.clip([Fixture.constant(0.5, count: 48_000)], start: 1.99, store: store)
        newClip.crossfadeOverlaps = true
        let result = RecordingResult(clips: [.init(trackID: trackID, clip: newClip)], newTracks: [], dropouts: [], startTime: 1.99, duration: 1, punch: RecordingOptions.PunchAndRoll(punchTime: 2, preRoll: 1, crossfade: 0.01), latencyCompensation: 0, recoveryJournal: nil)
        result.apply(to: &project)
        let clips = project.tracks[0].clips
        #expect(clips.count == 2)
        #expect(abs(clips[0].end - 2) < 1e-9)
        #expect(clips[0].trimEnd == 96_000)
        #expect(clips[1].start == 1.99)
        // Rendering crossfades old → new over the 10 ms overlap.
        let (core, builder) = Fixture.core()
        Fixture.publish(project, store: store, on: core, builder: builder)
        Fixture.play(core, from: 0)
        let out = Fixture.render(core, frames: 100_000, block: 1_000)[0]
        let centre = Float(0.5.squareRoot())
        #expect(abs(out[95_000] - 0.25 * centre) < 1e-6)
        #expect(abs(out[96_500] - 0.5 * centre) < 1e-6)
        let mid = 95_760
        let g = MixMath.equalPowerCrossfade(Double(mid - 95_520) / 480)
        #expect(abs(out[mid] - (0.25 * Float(g.fadingOut) + 0.5 * Float(g.fadingIn)) * centre) < 1e-5)
    }

    @Test func writerContinuesOnAFallbackDevice() throws {
        let store = try Fixture.store()
        let capture = CaptureControl()
        let first = InputCore(channels: 1, sampleRate: Fixture.rate, maxFrames: 4_096, capture: capture)
        capture.startNow()
        let target = TakeTarget(trackID: UUID(), inputChannels: [0], clipName: "R", newTrackName: nil)
        let writer = RecordingWriter(plan: RecordingTests.plan(targets: [target]), source: CaptureSource(first), store: store)
        writer.start()
        var t = 0.0
        RecordingTests.feed(first, frames: 4_800, block: 480, sampleTime: &t)
        let second = InputCore(channels: 2, sampleRate: Fixture.rate, maxFrames: 4_096, capture: capture)
        writer.switchSource(CaptureSource(second), gap: 0.05)
        var t2 = 0.0
        RecordingTests.feed(second, frames: 4_800, block: 480, sampleTime: &t2)
        capture.disarm()
        let result = writer.finish()
        let clip = try #require(result.clips.first?.clip)
        #expect(clip.channels[0].length == 4_800 + 2_400 + 4_800)
        #expect(result.dropouts.count == 1)
        #expect(abs(result.dropouts[0].start - 0.1) < 1e-9)
    }
}
