import Foundation
import SoniqueDSP
import Testing
@testable import SoniquePlugins

@Suite struct ProcessorTests {
    @Test func instantiatesAppleUnitsOutOfProcess() async throws {
        for id in [Fixtures.delay, Fixtures.lowpass] {
            guard let host = await Fixtures.load(id) else { return }
            #expect(host.isOutOfProcess, "\(id) should run in a separate process")
            #expect(host.componentID == id)
            #expect(host.manufacturerName == "Apple")
            #expect(host.kind == .effect)
            #expect(!host.isInvalidated)
            #expect(host.audioUnit.parameterTree?.allParameters.isEmpty == false)
        }
    }

    @Test func lowpassAttenuatesHighFrequencies() async throws {
        guard let host = await Fixtures.load(Fixtures.lowpass) else { return }
        let processor = AudioUnitProcessor(host: host)
        processor.prepare(sampleRate: 48_000, maximumFrames: 512, channelCount: 2)
        #expect(processor.isPrepared, "\(String(describing: processor.lastError))")
        var p = EffectParameters()
        p.set(String(Fixtures.lowpassCutoff), 1_000)
        processor.setParameters(p)

        let n = 48_000
        func gain(_ hz: Double) -> Double {
            processor.reset()
            let x = Signal.sine(hz, count: n)
            // 700-frame calls exercise slicing into the unit's 512-frame maximum.
            let y = Signal.runRealtime(processor, [x, x], block: 700)
            #expect(y[0].count == n)
            #expect(y[1].count == n)
            let tail = n / 2..<n
            return Signal.db(Signal.rms(y[1][tail])) - Signal.db(Signal.rms(x[tail]))
        }
        let low = gain(100)
        let high = gain(10_000)
        #expect(abs(low) < 1, "100 Hz passes (\(low) dB)")
        #expect(high < -30, "10 kHz attenuated (\(high) dB)")
        #expect(processor.renderErrorCount == 0)
    }

    @Test func monoHostWithStereoUnitAndBypass() async throws {
        guard let host = await Fixtures.load(Fixtures.lowpass) else { return }
        let processor = AudioUnitProcessor(host: host)
        processor.prepare(sampleRate: 44_100, maximumFrames: 256, channelCount: 1)
        #expect(processor.isPrepared)
        processor.setParameters(EffectParameters([String(Fixtures.lowpassCutoff): .number(500)]))
        let x = Signal.sine(8_000, sampleRate: 44_100, count: 8_192)
        let wet = Signal.runRealtime(processor, [x], block: 256)
        #expect(Signal.db(Signal.rms(wet[0][4096...])) < Signal.db(Signal.rms(x[4096...])) - 30)

        // Bypass: zero-latency unit → output is bit-identical to the input.
        processor.setParameters(EffectParameters([AudioUnitProcessor.bypassKey: .number(1)]))
        #expect(processor.isBypassed)
        let dry = Signal.runRealtime(processor, [x], block: 256)
        #expect(dry[0] == x)
    }

    @Test func latencyReportedAndBypassIsLatencyMatched() async throws {
        guard let host = await Fixtures.load(Fixtures.limiter) else { return }
        let processor = AudioUnitProcessor(host: host)
        processor.prepare(sampleRate: 48_000, maximumFrames: 512, channelCount: 2)
        let latency = processor.latencyFrames
        #expect(latency == Int((host.latency * 48_000).rounded()))
        #expect(latency > 0, "AUPeakLimiter has look-ahead latency")
        #expect(processor.tailFrames > 0)

        // Quiet signal: the limiter is transparent apart from its delay.
        let x = Signal.sine(440, count: 16_384, amplitude: 0.1)
        let wet = Signal.runRealtime(processor, [x, x], block: 512)
        var maxError: Float = 0
        for i in latency..<x.count { maxError = max(maxError, abs(wet[0][i] - x[i - latency])) }
        #expect(maxError < 1e-3, "processed output is the input delayed by the reported latency")

        processor.reset()
        processor.isBypassed = true
        let dry = Signal.runRealtime(processor, [x, x], block: 512)
        for i in 0..<latency { #expect(dry[0][i] == 0) }
        for i in latency..<x.count where dry[1][i] != x[i - latency] {
            Issue.record("bypass must delay by exactly the latency (frame \(i))")
            break
        }
    }

    @Test func formatChangesReallocate() async throws {
        guard let host = await Fixtures.load(Fixtures.delay) else { return }
        let processor = AudioUnitProcessor(host: host)
        processor.prepare(sampleRate: 48_000, maximumFrames: 128, channelCount: 2)
        #expect(processor.preparedFormat?.maximumFrames == 128)
        processor.prepare(sampleRate: 96_000, maximumFrames: 1_024, channelCount: 2)
        #expect(processor.preparedFormat == .init(sampleRate: 96_000, maximumFrames: 1_024, channelCount: 2, unitInputChannels: 2, unitOutputChannels: 2))
        #expect(host.audioUnit.outputBusses[0].format.sampleRate == 96_000)
        #expect(host.audioUnit.maximumFramesToRender == 1_024)
        let y = Signal.runRealtime(processor, [Signal.sine(100, count: 4_096), Signal.sine(100, count: 4_096)], block: 1_024)
        #expect(y[0].count == 4_096)
        #expect(processor.renderErrorCount == 0)
    }
}
