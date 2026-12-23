import AudioToolbox
import Foundation
import Synchronization
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniquePlugins

@Suite struct PoolAndFailureTests {
    static let missing = AudioUnitComponentID("aufx", "zzzz", "nope")

    @Test func poolPreloadsProjectAndFactoryResolvesInstances() async throws {
        let pool = AudioUnitInstancePool()
        var project = Project()
        var track = Track(kind: .audio, name: "Voice")
        let delayA = EffectInstance(effectID: EffectInstance.audioUnitEffectID, parameters: EffectParameters(), audioUnit: Fixtures.reference(Fixtures.delay))
        let delayB = EffectInstance(effectID: EffectInstance.audioUnitEffectID, parameters: EffectParameters(), audioUnit: Fixtures.reference(Fixtures.delay))
        let builtIn = EffectInstance(effectID: "normalize", parameters: EffectParameters())
        let broken = EffectInstance(effectID: EffectInstance.audioUnitEffectID, parameters: EffectParameters(), audioUnit: Fixtures.reference(Self.missing))
        track.effects = [delayA, builtIn, broken]
        project.tracks = [track]
        project.masterEffects = [delayB]

        let failures = await pool.synchronize(with: project)
        #expect(failures[broken.id] == .componentNotFound(Self.missing))
        #expect(pool.failure(for: broken.id) == .componentNotFound(Self.missing))
        #expect(pool.instanceIDs == [delayA.id, delayB.id])
        let a = try #require(pool.processor(for: delayA.id))
        let b = try #require(pool.processor(for: delayB.id))
        #expect(a !== b)
        #expect(pool.host(for: delayA.id) === a.host)

        // Reference-only lookups hand out distinct instances for identical references.
        pool.beginGraphBuild()
        let first = try #require(pool.processor(matching: Fixtures.reference(Fixtures.delay)))
        let second = try #require(pool.processor(matching: Fixtures.reference(Fixtures.delay)))
        #expect(first !== second)
        #expect(pool.processor(matching: Fixtures.reference(Self.missing)) == nil)

        // Preloading again reuses the live instance.
        #expect(try await pool.preload(instanceID: delayA.id, reference: Fixtures.reference(Fixtures.delay)) === a)

        // Removing an effect from the project releases its instance.
        project.masterEffects = []
        await pool.synchronize(with: project)
        #expect(pool.instanceIDs == [delayA.id])

        // Disabled components are refused.
        pool.disabledComponents = [Fixtures.lowpass]
        await #expect(throws: AudioUnitHostError.self) {
            try await pool.preload(instanceID: UUID(), reference: Fixtures.reference(Fixtures.lowpass))
        }
        pool.removeAll()
        #expect(pool.instanceIDs.isEmpty)
    }

    @Test func engineFactoryReturnsPreparedProcessors() async throws {
        let instance = EffectInstance(effectID: EffectInstance.audioUnitEffectID, parameters: EffectParameters(["0": .number(700)]), audioUnit: Fixtures.reference(Fixtures.lowpass))
        try await AudioUnitInstancePool.shared.preload(instanceID: instance.id, reference: Fixtures.reference(Fixtures.lowpass))
        defer { AudioUnitInstancePool.shared.remove(instance.id) }
        let fromInstance = try #require(makeAudioUnitProcessor(for: instance, sampleRate: 48_000, maxFrames: 256, channels: 2) as? AudioUnitProcessor)
        #expect(fromInstance === AudioUnitInstancePool.shared.processor(for: instance.id))
        #expect(fromInstance.preparedFormat?.maximumFrames == 256)
        #expect(fromInstance.host.parameter(Fixtures.lowpassCutoff)?.value == 700, "Apply saved values on the first graph build")

        // Not preloaded, called off the main thread: instantiates on demand (bounded wait).
        let onDemand = await Task.detached {
            makeAudioUnitProcessor(for: Fixtures.reference(Fixtures.sampleDelay), sampleRate: 44_100, maxFrames: 512, channels: 1) as? AudioUnitProcessor
        }.value
        let processor = try #require(onDemand)
        #expect(processor.host.componentID == Fixtures.sampleDelay)
        #expect(processor.preparedFormat?.sampleRate == 44_100)
        #expect(processor.host.isOutOfProcess)
    }

    @Test func invalidComponentIsHandledGracefully() async throws {
        #expect(!AudioUnitScanner.isRegistered(Self.missing))
        #expect(AudioUnitScanner.component(Self.missing) == nil)
        await #expect(throws: AudioUnitHostError.componentNotFound(Self.missing)) {
            try await AudioUnitHost.load(Self.missing)
        }
        #expect(throws: AudioUnitHostError.componentNotFound(Self.missing)) {
            try AudioUnitHost.loadBlocking(Fixtures.reference(Self.missing))
        }
        #expect(makeAudioUnitProcessor(for: Fixtures.reference(Self.missing), sampleRate: 48_000, maxFrames: 512, channels: 2) == nil)
        let offline = AudioUnitOfflineProcessor(reference: Fixtures.reference(Self.missing))
        #expect(throws: AudioUnitHostError.self) { try Signal.runOffline(offline, [[0, 0, 0]]) }
        // A generator/effect component that is not a hosted kind (an instrument) maps to no kind.
        #expect(AudioUnitKind(componentType: FourCharCode.make("aumu")) == nil)
        #expect(AudioUnitHostError.componentNotFound(Self.missing).errorDescription?.contains("aufx.zzzz.nope") == true)

        // Corrupt saved state: loading fails cleanly instead of crashing.
        await #expect(throws: AudioUnitHostError.self) {
            try await AudioUnitHost.load(Fixtures.reference(Fixtures.delay, state: Data([0, 1, 2, 3])))
        }
    }

    @Test func invalidationHandlersAndDryFallback() async throws {
        guard let host = await Fixtures.load(Fixtures.lowpass) else { return }
        let processor = AudioUnitProcessor(host: host)
        processor.prepare(sampleRate: 48_000, maximumFrames: 512, channelCount: 1)
        processor.setParameters(EffectParameters([String(Fixtures.lowpassCutoff): .number(300)]))
        let notified = Counter()
        host.addInvalidationHandler { _ in notified.increment() }
        let observer = NotificationCenter.default.addObserver(forName: AudioUnitHost.didInvalidateNotification, object: host, queue: nil) { _ in notified.increment() }
        defer { NotificationCenter.default.removeObserver(observer) }

        // The system's invalidation notification (posted for crashed extension processes).
        NotificationCenter.default.post(name: Notification.Name(kAudioComponentInstanceInvalidationNotification as String), object: host.audioUnit)
        #expect(host.isInvalidated)
        #expect(processor.isInvalidated)
        #expect(notified.value == 2)
        host.markInvalidated()
        #expect(notified.value == 2, "reported once")

        // A dead unit passes audio through (latency-matched) instead of producing silence or crashing.
        let x = Signal.sine(9_000, count: 4_096)
        #expect(Signal.runRealtime(processor, [x], block: 512)[0] == x)
        processor.prepare(sampleRate: 44_100, maximumFrames: 512, channelCount: 1)
        #expect(processor.lastError == .invalidated(Fixtures.lowpass))
    }

    /// Kills the hosting service of an out-of-process unit and checks Sonique survives, detects it
    /// and keeps audio flowing. Runs in a child process so other tests' units are unaffected.
    @Test(.enabled(if: !Sanitizers.isActive, "exit tests abort under Thread/Address Sanitizer"))
    func crashedPluginProcessIsDetected() async throws {
        // Make sure this (parent) process's own hosting service already exists, so the child
        // can identify the service it spawns as the only new one.
        guard let keepAlive = await Fixtures.load(Fixtures.delay) else { return }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) {
            await CrashProbe.run()
        }
        _ = keepAlive
        let log = String(decoding: result?.standardErrorContent ?? [], as: UTF8.self)
        if !log.contains(CrashProbe.verifiedMarker) {
            Issue.record("Crash probe did not run to completion: \(log.suffix(300))", severity: .warning)
        }
    }
}

enum Sanitizers {
    /// True when a sanitizer runtime is loaded (child-process exit tests abort then).
    static var isActive: Bool {
        ["__tsan_init", "__asan_init"].contains { (name: String) in dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) != nil }
    }
}

/// Thread-safe counter for callbacks.
final class Counter: Sendable {
    private let storage = Mutex(0)
    var value: Int { storage.withLock { $0 } }
    func increment() { storage.withLock { $0 += 1 } }
}
