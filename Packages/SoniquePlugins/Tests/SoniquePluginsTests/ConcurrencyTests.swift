import Foundation
import SoniqueDSP
import Testing
@testable import SoniquePlugins

@Suite struct ConcurrencyTests {
    /// Two out-of-process instances rendered on different threads at once (playback + offline apply)
    /// produce exactly what each produces alone.
    @Test func concurrentInstancesRenderIndependently() async throws {
        guard let a = await Fixtures.load(Fixtures.lowpass), let b = await Fixtures.load(Fixtures.lowpass) else { return }
        let pa = AudioUnitProcessor(host: a)
        let pb = AudioUnitProcessor(host: b)
        for p in [pa, pb] {
            p.prepare(sampleRate: 48_000, maximumFrames: 512, channelCount: 2)
            p.setParameters(EffectParameters([String(Fixtures.lowpassCutoff): .number(20_000)]))
        }
        let xa = Signal.sine(440, count: 480_000, amplitude: 0.5)
        let xb = Signal.sine(1_000, count: 480_000, amplitude: 0.25)
        pa.reset()
        pb.reset()
        let serialA = Signal.runRealtime(pa, [xa, xa], block: 512)
        let serialB = Signal.runRealtime(pb, [xb, xb], block: 512)
        pa.reset()
        pb.reset()
        async let ya = Task.detached { Signal.runRealtime(pa, [xa, xa], block: 512) }.value
        async let yb = Task.detached { Signal.runRealtime(pb, [xb, xb], block: 512) }.value
        let (ca, cb) = await (ya, yb)
        var diffA: Float = 0, diffB: Float = 0
        for i in 0..<xa.count {
            diffA = max(diffA, abs(ca[0][i] - serialA[0][i]))
            diffB = max(diffB, abs(cb[0][i] - serialB[0][i]))
        }
        #expect(diffA < 1e-6, "A differs by \(diffA)")
        #expect(diffB < 1e-6, "B differs by \(diffB)")
    }
}
