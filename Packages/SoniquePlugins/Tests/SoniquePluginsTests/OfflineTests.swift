import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniquePlugins

@Suite struct OfflineTests {
    @Test func offlineAdapterCompensatesLatencyAndPreservesLength() async throws {
        let processor: AudioUnitOfflineProcessor
        do {
            processor = try await AudioUnitOfflineProcessor.make(reference: Fixtures.reference(Fixtures.limiter))
        } catch {
            Issue.record("AUPeakLimiter unavailable: \(error.localizedDescription)", severity: .warning)
            return
        }
        let x = Signal.sine(440, count: 30_001, amplitude: 0.1)
        let y = try Signal.runOffline(processor, [x, x], chunk: 3_000)
        #expect(processor.latencyFrames > 0)
        #expect(y.count == 2)
        #expect(y[0].count == x.count)
        #expect(y[1].count == x.count)
        var maxError: Float = 0
        for i in 0..<x.count { maxError = max(maxError, abs(y[0][i] - x[i])) }
        #expect(maxError < 1e-3, "latency-compensated output lines up with the input (max error \(maxError))")
    }

    @Test func offlineLowpassWithParametersBlockingLoad() throws {
        // Lazy instantiation in `prepare` (the path the effect catalog uses), off the main thread.
        let processor = AudioUnitOfflineProcessor(reference: Fixtures.reference(Fixtures.lowpass), parameters: EffectParameters([String(Fixtures.lowpassCutoff): .number(800)]))
        let x = Signal.sine(12_000, count: 20_000)
        let y = try Signal.runOffline(processor, [x], chunk: 4_096)
        #expect(y[0].count == x.count)
        #expect(Signal.db(Signal.rms(y[0][10_000...])) < Signal.db(Signal.rms(x[10_000...])) - 30)
    }

    @Test func generatorProducesRequestedLengthWithoutInput() throws {
        let processor = AudioUnitOfflineProcessor(reference: Fixtures.reference(Fixtures.speech))
        #expect(processor.isGenerator)
        // Host feeds no chunks at all: finish() must render the full requested length.
        let y = try Signal.runOffline(processor, [[]], totalFrames: 12_345)
        #expect(y.count == 1)
        #expect(y[0].count == 12_345)
        #expect(y[0].allSatisfy { $0.isFinite })

        // Host feeds silent chunks: the generator follows them and stops at totalFrames.
        let stereo = AudioUnitOfflineProcessor(reference: Fixtures.reference(Fixtures.speech))
        let silence = [Float](repeating: 0, count: 5_000)
        let z = try Signal.runOffline(stereo, [silence, silence], chunk: 1_024)
        #expect(z.map { $0.count } == [5_000, 5_000])
    }

    @Test func effectDescriptorAppliesDestructively() throws {
        let info = try #require(AudioUnitScanner.component(Fixtures.lowpass))
        let descriptor = AudioUnitEffectDescriptors.descriptor(for: info)
        let processor = descriptor.makeOffline(EffectParameters([String(Fixtures.lowpassCutoff): .number(500)]))
        let x = Signal.sine(9_000, count: 16_000)
        let y = try Signal.runOffline(processor, [x, x])
        #expect(y[0].count == x.count)
        #expect(Signal.db(Signal.rms(y[0][8_000...])) < -30)
    }
}
