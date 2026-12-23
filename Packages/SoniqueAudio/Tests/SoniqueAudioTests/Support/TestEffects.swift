import Foundation
import Synchronization
import SoniqueCore
import SoniqueDSP
@testable import SoniqueAudio

/// Deterministic real-time processors for engine tests (the effect registry is filled by
/// other modules). Parameters cross threads through `AtomicParameterBank`.
enum TestEffects {
    static let gainID = "test.gain"
    static let lowpassID = "test.lowpass"
    static let delayID = "test.delay"

    static func gain(_ db: Double, wet: Double = 1) -> EffectInstance {
        EffectInstance(effectID: gainID, parameters: EffectParameters(["gainDB": .number(db)]), wetDry: wet)
    }

    static func lowpass(_ hz: Double) -> EffectInstance {
        EffectInstance(effectID: lowpassID, parameters: EffectParameters(["frequency": .number(hz)]))
    }

    static func delay(_ frames: Int, wet: Double = 1) -> EffectInstance {
        EffectInstance(effectID: delayID, parameters: EffectParameters(["frames": .number(Double(frames))]), wetDry: wet)
    }

    /// A factory that also counts how many processors it created.
    static func counting() -> (RealtimeEffectFactory, @Sendable () -> Int) {
        let count = Mutex(0)
        let f: RealtimeEffectFactory = { i, sr, mf, ch in
            count.withLock { $0 += 1 }
            return factory(i, sr, mf, ch)
        }
        return (f, { count.withLock { $0 } })
    }

    static let factory: RealtimeEffectFactory = { instance, sampleRate, maxFrames, channels in
        let p: (any RealtimeProcessor)?
        switch instance.effectID {
        case gainID: p = GainProcessor()
        case lowpassID: p = LowpassProcessor()
        case delayID: p = DelayProcessor(frames: instance.parameters.int("frames"))
        default: p = nil
        }
        p?.prepare(sampleRate: sampleRate, maximumFrames: maxFrames, channelCount: channels)
        p?.setParameters(instance.parameters)
        return p
    }
}

final class GainProcessor: RealtimeProcessor, @unchecked Sendable {
    private let bank = AtomicParameterBank(count: 1, initial: 1)
    func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {}
    func setParameters(_ parameters: EffectParameters) { bank.store(0, Decibels.toLinear(parameters.number("gainDB"))) }
    func reset() {}
    func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        let g = Float(bank.load(0))
        for c in RTRange(0, channelCount) { VectorOps.scale(channels[c], frameCount, by: g) }
    }
}

final class LowpassProcessor: RealtimeProcessor, @unchecked Sendable {
    private let bank = AtomicParameterBank(count: 1, initial: 1_000)
    private var sampleRate = 48_000.0
    private var states: UnsafeMutablePointer<BiquadState> = .allocate(capacity: 8)
    private var lastFrequency = -1.0
    private var coefficients = BiquadCoefficients.identity

    init() { states.initialize(repeating: BiquadState(), count: 8) }
    deinit { states.deallocate() }

    func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) { self.sampleRate = sampleRate }
    func setParameters(_ parameters: EffectParameters) { bank.store(0, parameters.number("frequency", 1_000)) }
    func reset() { for i in RTRange(0, 8) { states[i].reset() } }
    func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        let f = bank.load(0)
        if f != lastFrequency {
            lastFrequency = f
            coefficients = .design(.lowPass, frequency: f, sampleRate: sampleRate)
        }
        // Per-sample ticks without the block-end denormal flush of `BiquadState.process`,
        // so the output does not depend on the block size.
        for c in RTRange(0, min(channelCount, 8)) {
            let io = channels[c]
            for i in RTRange(0, frameCount) { io[i] = Float(states[c].tick(Double(io[i]), coefficients)) }
        }
    }
}

/// A pure delay that reports its delay as latency (for plugin delay compensation tests).
final class DelayProcessor: RealtimeProcessor, @unchecked Sendable {
    let frames: Int
    private var lines: [DelayLine] = []
    private var pointers: UnsafeMutablePointer<DelayLine>?
    private var count = 0

    init(frames: Int) { self.frames = max(frames, 0) }
    deinit {
        pointers?.deinitialize(count: count)
        pointers?.deallocate()
    }

    func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        lines = (0..<channelCount).map { _ in DelayLine(maximumDelay: frames + 1) }
        let p = UnsafeMutablePointer<DelayLine>.allocate(capacity: max(channelCount, 1))
        for (i, l) in lines.enumerated() { (p + i).initialize(to: l) }
        pointers = p
        count = channelCount
    }

    func setParameters(_ parameters: EffectParameters) {}
    func reset() { for l in lines { l.reset() } }
    var latencyFrames: Int { frames }

    func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        guard let pointers, frames > 0 else { return }
        for c in RTRange(0, min(channelCount, count)) {
            let line = pointers[c]
            let io = channels[c]
            for i in RTRange(0, frameCount) {
                line.write(io[i])
                io[i] = line.read(delay: frames + 1)
            }
        }
    }
}
