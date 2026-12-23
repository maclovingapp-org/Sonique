import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueAudio

/// A heavy session: `tracks` tracks with overlapping, enveloped, faded clips and
/// `effectsPerTrack` real-time effects each, plus a master effect.
enum HeavySession {
    static func project(store: BlockStore, tracks: Int, effectsPerTrack: Int, seconds: Double = 2) throws -> Project {
        let n = Int(seconds * Fixture.rate)
        var list = [Track]()
        for i in 0..<tracks {
            let channels = i % 2 == 0 ? 2 : 1
            let data = (0..<channels).map { c in Fixture.sine(80 + 37 * Double(i) + Double(c), count: n, amplitude: 0.1) }
            var a = try Fixture.clip(data, start: 0, store: store)
            a.envelope = Envelope(points: [EnvelopePoint(time: 0.2, value: 0.5), EnvelopePoint(time: 1.5, value: 1.1, curve: 0.2)])
            a.fadeIn = Fade(length: 0.05)
            var b = try Fixture.clip(data, start: seconds * 0.75, store: store)
            b.fadeOut = Fade(length: 0.1, shape: .logarithmic)
            var t = Fixture.track("T\(i)", channels: channels, clips: [a, b])
            t.pan = Double(i % 5) / 5 - 0.4
            t.effects = (0..<effectsPerTrack).map { k in
                k % 2 == 0 ? TestEffects.lowpass(500 + 100 * Double(i)) : TestEffects.gain(-1, wet: 0.8)
            }
            t.isMonitoring = i == 0
            list.append(t)
        }
        var p = Fixture.project(list)
        p.masterEffects = [TestEffects.lowpass(12_000)]
        return p
    }
}

@Suite(.serialized) struct RealtimeSafetyTests {
    /// Runs `body` on a fresh thread and waits for it.
    static func onThread(_ body: @escaping @Sendable () -> Void) {
        let done = DispatchSemaphore(value: 0)
        let t = Thread {
            body()
            done.signal()
        }
        t.qualityOfService = .userInteractive
        t.start()
        done.wait()
    }

    @Test func renderCallbackNeverAllocates() throws {
        try #require(AllocationCounter.isAvailable, "malloc_logger hook unavailable")
        let store = try Fixture.store()
        let project = try HeavySession.project(store: store, tracks: 20, effectsPerTrack: 2)
        let (core, builder) = Fixture.core()
        let snapshot = Fixture.publish(project, store: store, on: core, builder: builder)
        // Live input (monitoring + capture) through the headless input path.
        let inputCore = InputCore(channels: 2, sampleRate: Fixture.rate, maxFrames: 1_024, capture: core.capture)
        inputCore.monitorEnabled.store(true)
        let bridge = InputBridge(ring: inputCore.monitorRing, channels: 2, inputRate: Fixture.rate, outputRate: Fixture.rate, inputBufferFrames: 512)
        core.inputs.publish(bridge, view: Unmanaged.passUnretained(bridge).toOpaque())
        core.monitoringActive.store(true)
        core.playthrough.store(true)
        core.metronomeEnabled.store(true)
        core.meteringEnabled.store(true)
        core.capture.startNow()
        let preview = PreviewSource(id: 1, buffers: [Fixture.sine(440, count: 480_000)], sampleRate: Fixture.rate, outputRate: Fixture.rate)
        core.previews.publish(preview, view: Unmanaged.passUnretained(preview).toOpaque())
        var play = EngineCommand(.play)
        play.plan = PlayPlan([PlaySegment(start: 0, end: Int64(2 * Fixture.rate))], loop: true, stopAtProjectEnd: false)
        play.recordStart = 0 // the metronome only clicks in a recording pass
        core.commands.push(play)

        let result = LockedBox<(Int, Int)>((0, 0))
        RealtimeSafetyTests.onThread {
            let frames = 512
            let out = PlanarBuffer(channels: 2, capacity: frames)
            let input = inputCore.planar
            for c in 0..<2 { for i in 0..<frames { input[c][i] = Float(sin(Double(i) * 0.01)) * 0.1 } }
            var speedCommand = EngineCommand(.setSpeed)
            speedCommand.value = 1.37
            // Warm up (first-use lazy statics), then count 10 s of rendering.
            for _ in 0..<8 {
                inputCore.ingest(frames: frames, hostTime: 0, sampleTime: -1)
                core.renderOutput(UnsafePointer(out.pointers), channelCount: 2, frames: frames, hostTime: 0)
            }
            let blocks = Int(10 * Fixture.rate) / frames
            let rendering = AllocationCounter.allocations {
                // RTRange: a `Range<Int>` loop itself allocates per iteration in debug builds.
                for b in RTRange(0, blocks) {
                    if b == blocks / 2 { core.commands.push(speedCommand) }
                    inputCore.ingest(frames: frames, hostTime: 0, sampleTime: -1)
                    core.renderOutput(UnsafePointer(out.pointers), channelCount: 2, frames: frames, hostTime: 0)
                }
            }
            // Positive control: the hook must see a deliberate allocation.
            let control = AllocationCounter.allocations {
                let p = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 16)
                p.deallocate()
            }
            result.value = (rendering, control)
        }
        #expect(result.value.1 > 0, "allocation hook did not observe a deliberate allocation")
        #expect(result.value.0 == 0, "render callback allocated \(result.value.0) times")
        withExtendedLifetime((snapshot, bridge, preview)) {}
    }

    @Test(.enabled(if: RealtimeSafetyTests.isOptimized, "performance is measured in release builds only"))
    func twentyTracksFortyEffectsAt128Frames() throws {
        let store = try Fixture.store()
        let project = try HeavySession.project(store: store, tracks: 20, effectsPerTrack: 2)
        let (core, builder) = Fixture.core()
        let snapshot = Fixture.publish(project, store: store, on: core, builder: builder)
        Fixture.play(core, from: 0, to: Int64(2 * Fixture.rate), loop: true)
        let frames = 128
        let budget = Double(frames) / Fixture.rate
        let stats = LockedBox<(mean: Double, p99: Double, max: Double)>((0, 0, 0))
        RealtimeSafetyTests.onThread {
            let out = PlanarBuffer(channels: 2, capacity: frames)
            var times = [Double]()
            let blocks = Int(10 * Fixture.rate) / frames
            times.reserveCapacity(blocks)
            // Warm up over one full loop so every mapped page has been touched once.
            for _ in 0..<(Int(2 * Fixture.rate) / frames + 10) { core.renderOutput(UnsafePointer(out.pointers), channelCount: 2, frames: frames, hostTime: 0) }
            for _ in 0..<blocks {
                let t0 = HostClock.now()
                core.renderOutput(UnsafePointer(out.pointers), channelCount: 2, frames: frames, hostTime: 0)
                times.append(HostClock.seconds(HostClock.now() - t0))
            }
            times.sort()
            let mean = times.reduce(0, +) / Double(times.count)
            stats.value = (mean, times[Int(Double(times.count) * 0.99)], times[times.count - 1])
        }
        let s = stats.value
        let machine = ProcessInfo.processInfo.machineDescription
        print(String(format: "[perf] 20 tracks × 2 RT effects @128 frames on %@: mean %.1f%%, p99 %.1f%%, max %.1f%% of the %.2f ms buffer", machine, 100 * s.mean / budget, 100 * s.p99 / budget, 100 * s.max / budget, budget * 1_000))
        #expect(s.mean / budget <= 0.40)
        withExtendedLifetime(snapshot) {}
    }

    static var isOptimized: Bool {
        #if DEBUG
        false
        #else
        true
        #endif
    }
}

extension ProcessInfo {
    /// CPU brand string (e.g. "Apple M1").
    var machineDescription: String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buffer = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
