import Foundation
import Testing
@testable import SoniqueDSP

/// Shared test signal helpers.
enum Signal {
    static func sine(_ hz: Double, sampleRate: Double = 48_000, count: Int, amplitude: Float = 1) -> [Float] {
        (0..<count).map { amplitude * Float(sin(2 * .pi * hz * Double($0) / sampleRate)) }
    }

    static func rmsDB(_ x: [Float]) -> Double {
        Double(Decibels.fromLinear(VectorOps.rms(x, x.count)))
    }

    /// Runs an offline processor over `input` in chunks and returns the output channels.
    static func run(_ p: any OfflineProcessor, _ input: [[Float]], sampleRate: Double = 48_000, chunk: Int = 4096, context: EffectContext = EffectContext()) throws -> [[Float]] {
        let frames = input.first?.count ?? 0
        try p.prepare(format: AudioFormatInfo(sampleRate: sampleRate, channelCount: input.count, totalFrames: Int64(frames)), context: context)
        func chunks(_ body: (AudioChunk) throws -> Void) rethrows {
            var pos = 0
            while pos < frames {
                let n = min(chunk, frames - pos)
                let ptrs = input.map { ch in ch.withUnsafeBufferPointer { UnsafeBufferPointer(rebasing: $0[pos..<(pos + n)]) } }
                try body(AudioChunk(channels: ptrs, frameCount: n, startFrame: Int64(pos)))
                pos += n
            }
        }
        if p.needsAnalysisPass { try chunks { try p.analyze($0) } }
        var out = AudioOutput(channelCount: p.outputChannelCount ?? input.count)
        try chunks { try p.process($0, into: &out) }
        try p.finish(into: &out)
        return out.channels
    }
}

@Suite struct PrimitivesTests {
    @Test func fftRoundTrip() {
        let n = 1024
        let fft = RealFFT(size: n)
        let x = Signal.sine(1000, count: n)
        var re = [Float](repeating: 0, count: n / 2 + 1), im = re, y = [Float](repeating: 0, count: n)
        fft.forward(x, real: &re, imag: &im)
        fft.inverse(real: re, imag: im, output: &y)
        for i in 0..<n { #expect(abs(x[i] - y[i]) < 1e-4) }
    }

    @Test func fftBinOfSine() {
        let n = 1024
        let fft = RealFFT(size: n)
        // Bin 32 exactly: f = 32 * 48000 / 1024 = 1500 Hz.
        let x = Signal.sine(1500, count: n)
        var p = [Float](repeating: 0, count: n / 2 + 1)
        fft.powerSpectrum(x, into: &p)
        let peak = p.indices.max { p[$0] < p[$1] }
        #expect(peak == 32)
        // |X[k]| = N/2 for a unit sine on-bin.
        #expect(abs(sqrt(p[32]) - Float(n / 2)) < 1)
    }

    @Test func stftIdentityIsTransparent() throws {
        final class Identity: OfflineProcessor {
            var stft: STFTProcessor?
            func prepare(format: AudioFormatInfo, context: EffectContext) throws {
                stft = STFTProcessor(fftSize: 1024, channelCount: format.channelCount, sampleRate: format.sampleRate)
            }
            func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws { stft!.process(chunk, into: &output) { _ in } }
            func finish(into output: inout AudioOutput) throws { stft!.finish(into: &output) { _ in } }
        }
        let x = Signal.sine(440, count: 10_000)
        let y = try Signal.run(Identity(), [x, x], chunk: 777)
        #expect(y[0].count == x.count)
        for i in 0..<x.count { #expect(abs(x[i] - y[1][i]) < 1e-3) }
    }

    @Test func resamplerLengthAndAccuracy() {
        let x = Signal.sine(1000, sampleRate: 44_100, count: 44_100)
        let y = SincResampler.resample(x, ratio: 48_000.0 / 44_100.0)
        #expect(y.count == 48_000)
        let ref = Signal.sine(1000, sampleRate: 48_000, count: 48_000)
        var err: Float = 0
        for i in 1000..<47_000 { err = max(err, abs(y[i] - ref[i])) }
        #expect(err < 2e-3)
    }

    @Test func notchKillsTone() {
        let sr = 48_000.0
        let c = BiquadCoefficients.design(.notch, frequency: 1000, sampleRate: sr, q: 2)
        var s = BiquadState()
        var x = Signal.sine(1000, count: 48_000)
        x.withUnsafeMutableBufferPointer { s.process($0.baseAddress!, count: $0.count, c) }
        let tail = Array(x[24_000...])
        #expect(Signal.rmsDB(tail) < -40)
    }

    @Test func butterworthOrdersHaveMinus3dBAtCutoff() {
        for order in [1, 2, 3, 4, 5, 8] {
            let secs = BiquadCascade.butterworth(highPass: false, order: order, frequency: 1000, sampleRate: 48_000)
            let db = secs.reduce(0) { $0 + $1.magnitudeDB(at: 1000, sampleRate: 48_000) }
            #expect(abs(db + 3.01) < 0.1, "order \(order): \(db)")
        }
    }

    @Test func ringBufferWrapsAndPreservesOrder() {
        let r = SPSCRingBuffer(capacity: 8)
        var out = [Float](repeating: 0, count: 8)
        var next: Float = 0
        var expected: Float = 0
        for _ in 0..<50 {
            let src = (0..<5).map { _ -> Float in next += 1; return next }
            #expect(r.write(src, count: 5) == 5)
            let n = r.read(into: &out, count: 5)
            for i in 0..<n {
                expected += 1
                #expect(out[i] == expected)
            }
        }
    }

    @Test func atomicBankRoundTrips() {
        let b = AtomicParameterBank(count: 4)
        b.store(2, -3.25)
        #expect(b.load(2) == -3.25)
        #expect(b.load(0) == 0)
    }
}

@Suite struct MeasurementPrimitiveTests {
    /// EBU Tech 3341 case 1: 1 kHz stereo sine at −23 dBFS reads −23 LUFS (±0.1).
    @Test func loudnessOfReferenceSine() {
        let amp = Float(Decibels.toLinear(-23.0))
        let x = Signal.sine(1000, count: 48_000 * 20, amplitude: amp)
        let m = LoudnessMeter.measure([x, x], sampleRate: 48_000)
        #expect(abs(m.integrated - -23) < 0.1, "\(m.integrated)")
    }

    @Test func truePeakExceedsSamplePeakForIntersampleOvers() {
        // fs/4 sine phased at 45° has sample peaks of 0.707 but a true peak of 1.0.
        let x: [Float] = (0..<48_000).map { Float(sin(Double.pi / 2 * Double($0) + .pi / 4)) }
        let m = LoudnessMeter.measure([x], sampleRate: 48_000)
        #expect(m.truePeak > -0.5, "\(m.truePeak)")
    }

    @Test func yinFindsPitch() {
        let x = Signal.sine(220, count: 4096)
        let e = PitchDetector.detect(x, sampleRate: 48_000)
        #expect(e != nil)
        #expect(abs((e?.frequency ?? 0) - 220) < 1)
        #expect(Pitch.name(frequency: 440).hasPrefix("A4"))
    }
}

@Suite struct AdapterTests {
    /// Regression: chunks larger than the adapter's 4096-frame slice must pass through intact.
    @Test func realtimeAdapterHandlesLargeChunks() throws {
        final class Gain: RealtimeProcessor, @unchecked Sendable {
            func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {}
            func setParameters(_ parameters: EffectParameters) {}
            func reset() {}
            func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
                for c in 0..<channelCount { VectorOps.scale(channels[c], frameCount, by: 0.5) }
            }
        }
        let x = Signal.sine(440, count: 25_000)
        for chunk in [1000, 4096, 10_000, 25_000] {
            let y = try Signal.run(RealtimeOfflineAdapter(Gain()), [x], chunk: chunk)
            #expect(y[0].count == x.count)
            var maxErr: Float = 0
            for i in 0..<x.count { maxErr = max(maxErr, abs(y[0][i] - x[i] * 0.5)) }
            #expect(maxErr < 1e-7, "chunk \(chunk)")
        }
    }
}
