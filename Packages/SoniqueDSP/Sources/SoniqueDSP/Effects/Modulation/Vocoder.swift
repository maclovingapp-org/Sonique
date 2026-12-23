import Accelerate
import Foundation

/// Vocoder (Audacity's vocoder.ny): the left channel is the modulator (voice), the right
/// channel (plus optional white noise and "radar needle" pulses) is the carrier. For each of
/// `bands` log-spaced bands from 20 Hz: the modulator's band envelope (|bandpass| → 8th-order
/// Butterworth low-pass at f / distance) multiplies the band-passed carrier, which is
/// band-passed again and summed. The result is normalised to 0 dB peak and written to both
/// channels ("Both Channels") or to the right channel only.
///
/// Mono input: as in Audacity, the carrier is noise/needles plus a sine at every band centre.
public final class Vocoder: OfflineProcessor {
    private let distance: Double
    private let rightOnly: Bool
    private let bandCount: Int
    private let trackVolume: Float
    private let noiseVolume: Float
    private let radarVolume: Float
    private let radarHz: Double
    private var sampleRate = 48_000.0
    private var channelCount = 1
    private var frequencies: [Double] = []
    private var bandPass: [BiquadCoefficients] = []
    private var envelopePass: [[BiquadCoefficients]] = []
    private var modState: [BiquadState] = []
    private var carState: [BiquadState] = []
    private var outState: [BiquadState] = []
    private var envState: [[BiquadState]] = []
    private var result: [Float] = []
    private var left: [Float] = []
    private var noise = FastRandom(seed: 0x564F_4344)
    private var framePosition: Int64 = 0
    private var mod: [Float] = []
    private var car: [Float] = []
    private var work: [Float] = []
    private var env: [Float] = []
    private var sum: [Float] = []

    public init(_ p: EffectParameters) {
        distance = max(p.number("distance", 20), 1)
        rightOnly = p.int("output") == 1
        bandCount = min(max(p.int("bands", 40), 10), 240)
        trackVolume = Float((p.number("carrierLevel", 100) / 100).squareRoot())
        noiseVolume = Float(pow(p.number("noiseLevel") / 100, 2))
        radarVolume = Float((p.number("radarLevel") / 100).squareRoot())
        radarHz = max(p.number("radarFrequency", 30), 1)
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        sampleRate = format.sampleRate
        channelCount = max(format.channelCount, 1)
        let octaves = log2(sampleRate / 2.205 / 20)
        let interval = octaves * 12 / Double(bandCount)
        let q = 2.0.squareRoot() / (octaves / Double(bandCount))
        var f = 20 * pow(2, interval / 2 / 12)
        frequencies = []
        for _ in 0..<bandCount {
            frequencies.append(f)
            f *= pow(2, interval / 12)
        }
        bandPass = frequencies.map { BiquadCoefficients.design(.bandPass, frequency: $0, sampleRate: sampleRate, q: q) }
        envelopePass = frequencies.map { BiquadCascade.butterworth(highPass: false, order: 8, frequency: max($0 / distance, 1), sampleRate: sampleRate) }
        modState = Array(repeating: BiquadState(), count: bandCount)
        carState = modState
        outState = modState
        envState = envelopePass.map { Array(repeating: BiquadState(), count: $0.count) }
        result = []
        result.reserveCapacity(Int(format.totalFrames))
        left = []
        framePosition = 0
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        let n = chunk.frameCount
        guard n > 0 else { return }
        mod = Array(chunk.channels[0].prefix(n))
        if rightOnly && channelCount > 1 { left.append(contentsOf: mod) }
        makeCarrier(chunk)
        sum = [Float](repeating: 0, count: n)
        if work.count < n {
            work = [Float](repeating: 0, count: n)
            env = work
        }
        for b in 0..<bandCount {
            work.withMutableBase { w in
                env.withMutableBase { e in
                    mod.withBase { e.update(from: $0, count: n) }
                    modState[b].process(e, count: n, bandPass[b])
                    vDSP_vabs(e, 1, e, 1, vDSP_Length(n))
                    for s in 0..<envelopePass[b].count { envState[b][s].process(e, count: n, envelopePass[b][s]) }
                    car.withBase { w.update(from: $0, count: n) }
                    carState[b].process(w, count: n, bandPass[b])
                    vDSP_vmul(w, 1, e, 1, w, 1, vDSP_Length(n))
                    outState[b].process(w, count: n, bandPass[b])
                    sum.withMutableBase { VectorOps.mixAdd(w, into: $0, n) }
                }
            }
        }
        result.append(contentsOf: sum)
        framePosition += Int64(n)
    }

    private func makeCarrier(_ chunk: AudioChunk) {
        let n = chunk.frameCount
        if channelCount > 1 {
            car = Array(chunk.channels[1].prefix(n))
            if trackVolume < 1 { VectorOps.scale(&car, n, by: trackVolume) }
        } else {
            car = [Float](repeating: 0, count: n)
            let amp = 0.5 * trackVolume / Float(bandCount)
            if amp > 0 {
                for f in frequencies {
                    let w = 2 * Double.pi * f / sampleRate
                    for i in 0..<n { car[i] += amp * Float(sin(w * Double(framePosition + Int64(i)))) }
                }
            }
        }
        if radarVolume > 0 {
            let period = max(Int((sampleRate / radarHz).rounded()), 1)
            for i in 0..<n where (framePosition + Int64(i)) % Int64(period) == 0 { car[i] += radarVolume }
        }
        if noiseVolume > 0 {
            for i in 0..<n { car[i] += noiseVolume * noise.bipolar() }
        }
    }

    public func finish(into output: inout AudioOutput) throws {
        let peak = VectorOps.peak(result, result.count)
        if peak > 0 { VectorOps.scale(&result, result.count, by: 1 / peak) }
        if channelCount == 1 {
            output.append(channel: 0, result)
        } else {
            for c in 0..<channelCount {
                output.append(channel: c, rightOnly && c == 0 ? left : result)
            }
        }
        result = []
        left = []
    }
}
