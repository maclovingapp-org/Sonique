import CoreAudio
import Foundation
import SoniqueCore
import SoniqueDSP
import Synchronization
import Testing
@testable import SoniqueAudio

@Suite struct SnapshotExchangeTests {
    final class Owner: @unchecked Sendable {
        let onDeinit: @Sendable () -> Void
        let view = UnsafeMutableRawPointer.allocate(byteCount: 8, alignment: 8)
        init(_ onDeinit: @escaping @Sendable () -> Void) { self.onDeinit = onDeinit }
        deinit {
            view.deallocate()
            onDeinit()
        }
    }

    @Test func retiredOwnersAreFreedOnlyAfterTheReaderLetsGo() {
        let freed = LockedBox(0)
        let exchange = RealtimeExchange<Owner>()
        let a = Owner { freed.value += 1 }
        exchange.publish(a, view: a.view)
        let seen = exchange.acquire()
        #expect(seen == a.view)
        let b = Owner { freed.value += 1 }
        #expect(exchange.publish(b, view: b.view) == false)
        #expect(exchange.retiredCount == 1)
        exchange.release()
        #expect(exchange.reclaim())
        #expect(exchange.retiredCount == 0)
        withExtendedLifetime((a, b)) {}
    }

    /// The render thread renders continuously while snapshots are rebuilt and swapped as
    /// fast as possible from other threads. Must not crash, glitch to NaN, or leak.
    @Test func snapshotSwapUnderConcurrentUpdates() throws {
        let store = try Fixture.store()
        let base = try HeavySession.project(store: store, tracks: 4, effectsPerTrack: 2, seconds: 0.5)
        let (core, _) = Fixture.core()
        let service = SnapshotService(factory: TestEffects.factory)
        service.attach(core.snapshots)
        service.request(project: base, store: store, options: SnapshotOptions())
        service.flush()
        Fixture.play(core, from: 0, to: 24_000, loop: true)
        let running = AtomicFlag(true)
        let finite = AtomicFlag(true)
        let rendered = Atomic<Int>(0)
        let renderDone = DispatchSemaphore(value: 0)
        let thread = Thread {
            let out = PlanarBuffer(channels: 2, capacity: 256)
            while running.load() {
                core.renderOutput(UnsafePointer(out.pointers), channelCount: 2, frames: 256, hostTime: 0)
                if !VectorOps.peak(out[0], 256).isFinite { finite.store(false) }
                rendered.add(1, ordering: .relaxed)
            }
            renderDone.signal()
        }
        thread.start()
        DispatchQueue.concurrentPerform(iterations: 4) { worker in
            for i in 0..<60 {
                var p = base
                p.tracks[worker % p.tracks.count].gainDB = -Double(i % 12)
                p.tracks[(worker + 1) % p.tracks.count].effects[0].parameters.set("frequency", 300 + Double(i * 10))
                service.request(project: p, store: store, options: SnapshotOptions())
            }
        }
        service.flush()
        Thread.sleep(forTimeInterval: 0.05)
        running.store(false)
        renderDone.wait()
        #expect(finite.load())
        #expect(rendered.load(ordering: .relaxed) > 0)
        // Once the reader is idle every retired snapshot is freed.
        #expect(core.snapshots.reclaim())
        #expect(core.snapshots.retiredCount == 0)
    }
}

@Suite struct LatencyMeasurementTests {
    @Test func crossCorrelationFindsTheLoopbackDelay() {
        let sr = 48_000.0
        let signal = LatencyMeasurement.testSignal(sampleRate: sr)
        var noise = FastRandom(seed: 7)
        for lag in [0, 137, 612, 4_321] {
            var recorded = [Float](repeating: 0, count: lag) + signal.map { $0 * 0.3 } + [Float](repeating: 0, count: 5_000)
            for i in recorded.indices { recorded[i] += noise.bipolar() * 0.01 }
            let e = LatencyMeasurement.estimate(reference: signal, recorded: recorded, sampleRate: sr, maxLag: 24_000)
            #expect(e?.lagFrames == lag)
            #expect((e?.confidence ?? 0) > 3)
            #expect(abs((e?.milliseconds ?? 0) - Double(lag) / 48) < 1e-9)
        }
    }

    @Test func noiseAloneHasLowConfidence() {
        let signal = LatencyMeasurement.testSignal(sampleRate: 48_000)
        var noise = FastRandom(seed: 3)
        let recorded = (0..<60_000).map { _ in noise.bipolar() * 0.2 }
        let e = LatencyMeasurement.estimate(reference: signal, recorded: recorded, sampleRate: 48_000, maxLag: 24_000)
        #expect((e?.confidence ?? 0) < 2.5)
    }
}

@Suite struct MeterTests {
    @Test func peakRMSAndStickyClipIndicator() {
        let m = MeterChannel()
        let half = [Float](repeating: 0.5, count: 48_000)
        m.update(half, half.count, sampleRate: 48_000)
        let r1 = m.take()
        #expect(r1.peak == 0.5)
        #expect(abs(r1.rms - 0.5) < 1e-6)
        #expect(r1.clips == 0)
        // Peak resets on read; RMS persists; clips stay until reset.
        let hot: [Float] = [1.2, -0.3]
        m.update(hot, 2, sampleRate: 48_000)
        let r2 = m.take()
        #expect(r2.peak == 1.2)
        #expect(r2.clips == 1)
        #expect(m.take().clips == 1)
        m.resetClips()
        #expect(m.take().clips == 0)
    }

    @Test func displayHoldsPeaks() {
        let m = MeterChannel()
        let d = MeterDisplay()
        var b = MeterBallistics()
        b.holdTime = 1
        m.update([0.5], 1, sampleRate: 48_000)
        let r1 = d.read(m, now: 10, ballistics: b)
        #expect(abs(r1.peakDB - Double(Decibels.fromLinear(Float(0.5)))) < 1e-6)
        m.update([0.1], 1, sampleRate: 48_000)
        let r2 = d.read(m, now: 10.5, ballistics: b)
        #expect(r2.holdDB == r1.peakDB)
        #expect(r2.peakDB < r1.peakDB)
    }
}

@Suite struct HardwareTests {
    /// Device tests run only when Core Audio reports hardware; otherwise they pass trivially.
    @Test func enumeratesDevicesWhenPresent() throws {
        let devices = AudioHardware.devices()
        guard !devices.isEmpty else { return }
        for d in devices {
            #expect(!d.uid.isEmpty)
            #expect(d.hasInput || d.hasOutput)
            #expect(d.bufferFrameRange.lowerBound >= 1)
        }
        if let out = AudioHardware.defaultDevice(.output) {
            #expect(devices.contains { $0.id == out && $0.isDefaultOutput })
            let latency = AudioHardware.latency(out, scope: .output)
            #expect(latency.totalSeconds >= latency.hardwareSeconds && latency.hardwareSeconds >= 0)
            #expect(AudioHardware.device(uid: devices.first { $0.id == out }?.uid ?? "") == out)
        }
    }

    @Test func outputUnitRendersTheCoreWhenAnOutputExists() throws {
        guard let device = AudioHardware.defaultDevice(.output), AudioHardware.channelCount(device, scope: .output) > 0 else { return }
        let core = EngineCore(sampleRate: 48_000)
        let unit = try OutputUnit(device: device, core: core)
        try unit.start()
        let deadline = Date().addingTimeInterval(2)
        while core.load.load() == 0, Date() < deadline { usleep(5_000) }
        unit.stop()
        #expect(core.load.load() > 0, "render callback was not called")
    }

    @MainActor
    @Test func facadeWorksWithoutHardwareObservation() async throws {
        let engine = AudioEngine(effectFactory: TestEffects.factory, observeHardware: false)
        #expect(engine.transportState == .stopped)
        await #expect(throws: RecordingError.noTracks) { try await engine.startRecording(RecordingOptions()) }
        let store = try Fixture.store()
        engine.setProject(Fixture.project([Fixture.track("A")]), store: store)
        engine.cursor = 3
        #expect(engine.playheadTime == 3)
        engine.playbackSpeed = 9
        #expect(engine.playbackSpeed == 3)
        var s = engine.settings
        s.metronomeEnabled = true
        engine.settings = s
        #expect(engine.core.metronomeEnabled.load())
        #expect(engine.meters.master().count == 2)
    }
}
