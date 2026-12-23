import Foundation
import SoniqueCore
import SoniqueDSP

/// Creates a prepared real-time processor for an effect instance (built-in or Audio Unit).
///
/// The returned processor must already be prepared for `sampleRate`, `maxFrames` and
/// `channels`, with the instance's parameters applied. Return nil when the effect cannot run
/// in real time; the rack then skips it.
public typealias RealtimeEffectFactory = @Sendable (EffectInstance, _ sampleRate: Double, _ maxFrames: Int, _ channels: Int) -> (any RealtimeProcessor)?

/// Default factories.
public enum RealtimeEffects {
    /// Builds built-in effects from `EffectRegistry`.
    public static let registryFactory: RealtimeEffectFactory = { instance, sampleRate, maxFrames, channels in
        guard let make = EffectRegistry.descriptor(id: instance.effectID)?.makeRealtime else { return nil }
        let processor = make(instance.parameters)
        processor.prepare(sampleRate: sampleRate, maximumFrames: maxFrames, channelCount: channels)
        processor.setParameters(instance.parameters)
        return processor
    }
}

/// Fixed-length multichannel delay line used for plugin delay compensation and for
/// delaying the dry signal of a latent effect. Real-time safe.
final class ChannelDelay: @unchecked Sendable {
    let channelCount: Int
    let capacity: Int
    private let mask: Int
    private let storage: UnsafeMutablePointer<Float>
    private var writePosition = 0
    private let scratch: UnsafeMutablePointer<Float>
    private let maxFrames: Int

    init(channels: Int, maximumDelay: Int, maxFrames: Int) {
        channelCount = max(channels, 1)
        var c = 1
        while c < maximumDelay + maxFrames + 1 { c <<= 1 }
        capacity = c
        mask = c - 1
        self.maxFrames = maxFrames
        storage = .allocate(capacity: channelCount * c)
        storage.initialize(repeating: 0, count: channelCount * c)
        scratch = .allocate(capacity: maxFrames)
        scratch.initialize(repeating: 0, count: maxFrames)
    }

    deinit {
        storage.deallocate()
        scratch.deallocate()
    }

    /// Whether this line can hold `delay` frames.
    func fits(delay: Int) -> Bool { delay + maxFrames < capacity }

    /// Delays `channels[c]` in place by `delay` frames (`delay` ≤ capacity − maxFrames).
    @inline(__always) func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount n: Int, frames: Int, delay: Int) {
        guard delay > 0, frames > 0 else { return }
        let count = min(n, channelCount)
        for c in RTRange(0, count) {
            let line = storage + c * capacity
            let io = channels[c]
            // Write the new block, then read the block `delay` frames back.
            copyIn(line, io, frames)
            copyOut(line, into: io, from: writePosition - delay, frames)
        }
        writePosition = (writePosition + frames) & mask
    }

    /// Same as `process` but reads delayed copies into `output` without modifying `input`.
    @inline(__always) func process(input: UnsafePointer<UnsafeMutablePointer<Float>>, output: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount n: Int, frames: Int, delay: Int) {
        let count = min(n, channelCount)
        for c in RTRange(0, count) {
            let line = storage + c * capacity
            copyIn(line, input[c], frames)
            copyOut(line, into: output[c], from: writePosition - delay, frames)
        }
        writePosition = (writePosition + frames) & mask
    }

    @inline(__always) private func copyIn(_ line: UnsafeMutablePointer<Float>, _ src: UnsafePointer<Float>, _ frames: Int) {
        let start = writePosition & mask
        let first = min(frames, capacity - start)
        (line + start).update(from: src, count: first)
        if frames > first { line.update(from: src + first, count: frames - first) }
    }

    @inline(__always) private func copyOut(_ line: UnsafeMutablePointer<Float>, into dst: UnsafeMutablePointer<Float>, from position: Int, _ frames: Int) {
        let start = position & mask
        let first = min(frames, capacity - start)
        dst.update(from: line + start, count: first)
        if frames > first { (dst + first).update(from: line, count: frames - first) }
    }

    func reset() {
        storage.update(repeating: 0, count: channelCount * capacity)
        writePosition = 0
    }
}

/// Persistent state of one rack effect, reused across snapshot rebuilds while the effect
/// instance keeps its identity and structure (so reverb tails and filter states survive).
final class EffectRuntime: @unchecked Sendable {
    struct Key: Hashable {
        var effectID: String
        var audioUnit: [UInt32]
        var channels: Int
        var sampleRate: Double
        var maxFrames: Int
    }

    let key: Key
    let processor: any RealtimeProcessor
    var parameters: EffectParameters
    /// Delays the dry signal by the processor latency when wet/dry < 1.
    private(set) var dryDelay: ChannelDelay?

    init(key: Key, processor: any RealtimeProcessor, parameters: EffectParameters) {
        self.key = key
        self.processor = processor
        self.parameters = parameters
    }

    static func key(for instance: EffectInstance, sampleRate: Double, maxFrames: Int, channels: Int) -> Key {
        let au = instance.audioUnit.map { [$0.type, $0.subtype, $0.manufacturer] } ?? []
        return Key(effectID: instance.effectID, audioUnit: au, channels: channels, sampleRate: sampleRate, maxFrames: maxFrames)
    }

    /// Ensures a dry delay line exists for `latency` (builder thread, before publishing).
    func prepareDryDelay(latency: Int) {
        guard latency > 0 else { return }
        if let d = dryDelay, d.fits(delay: latency) { return }
        dryDelay = ChannelDelay(channels: key.channels, maximumDelay: latency, maxFrames: key.maxFrames)
    }
}

/// Persistent per-track (and master) state: meters, fader ramp state and the plugin delay
/// compensation line. Owned by the snapshot builder, mutated only by the audio thread.
final class TrackRuntime: @unchecked Sendable {
    let channelCount: Int
    let meters: MeterGroup
    /// Gains actually applied last block (for click-free ramps when the fader moves).
    let appliedL: UnsafeMutablePointer<Float>
    let appliedR: UnsafeMutablePointer<Float>
    var hasApplied = false
    private(set) var compensation: ChannelDelay?
    let maxFrames: Int

    init(channels: Int, maxFrames: Int, meterChannels: Int = 2) {
        channelCount = channels
        self.maxFrames = maxFrames
        meters = MeterGroup(count: meterChannels)
        appliedL = .allocate(capacity: max(channels, 1))
        appliedR = .allocate(capacity: max(channels, 1))
        appliedL.initialize(repeating: 0, count: max(channels, 1))
        appliedR.initialize(repeating: 0, count: max(channels, 1))
    }

    deinit {
        appliedL.deallocate()
        appliedR.deallocate()
    }

    /// Ensures the compensation line can delay by `frames` (builder thread). A new line is
    /// created only when the required delay grows beyond the current capacity.
    func prepareCompensation(frames: Int) {
        guard frames > 0 else { return }
        if let c = compensation, c.fits(delay: frames) { return }
        compensation = ChannelDelay(channels: channelCount, maximumDelay: max(frames, 4096), maxFrames: maxFrames)
    }
}
