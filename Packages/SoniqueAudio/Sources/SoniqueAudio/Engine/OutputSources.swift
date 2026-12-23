import Foundation
import SoniqueDSP

/// Audio to audition through the output (effect preview, latency test signal).
final class PreviewSource: @unchecked Sendable {
    let id: Int
    let frames: Int
    let channelCount: Int
    /// Stamp the capture start at the host time playback of this preview begins.
    let alignsCapture: Bool
    let pointers: UnsafeMutablePointer<UnsafeMutablePointer<Float>>
    private let storage: UnsafeMutablePointer<Float>

    /// Copies (and if needed resamples, high quality, off the audio thread) planar buffers.
    init(id: Int, buffers: [[Float]], sampleRate: Double, outputRate: Double, alignsCapture: Bool = false) {
        self.id = id
        self.alignsCapture = alignsCapture
        let converted: [[Float]]
        if abs(sampleRate - outputRate) > 1e-6, sampleRate > 0 {
            converted = buffers.map { SincResampler.resample($0, ratio: outputRate / sampleRate) }
        } else {
            converted = buffers
        }
        channelCount = max(converted.count, 1)
        frames = converted.map(\.count).min() ?? 0
        storage = .allocate(capacity: max(channelCount * frames, 1))
        pointers = .allocate(capacity: channelCount)
        for c in RTRange(0, channelCount) {
            let dst = storage + c * frames
            if c < converted.count {
                converted[c].withBase { dst.initialize(from: $0, count: frames) }
            } else {
                dst.initialize(repeating: 0, count: frames)
            }
            (pointers + c).initialize(to: dst)
        }
    }

    deinit {
        storage.deallocate()
        pointers.deallocate()
    }
}

/// Bridges the input device's monitor ring into the output callback: converts the input
/// rate to the output rate with the real-time varispeed and compensates clock drift between
/// separate devices by nudging the ratio to hold the ring at its target fill.
final class InputBridge: @unchecked Sendable {
    let channelCount: Int
    let inputRate: Double
    let outputRate: Double
    let ring: SPSCRingBuffer
    /// Planar output-rate frames produced by the last `pull`.
    let output: PlanarBuffer
    let targetFill: Int
    private let resampler = VarispeedProcessor()
    private let input: PlanarBuffer
    private let interleaved: UnsafeMutablePointer<Float>
    private let scratchFrames: Int
    private var primed = false

    init(ring: SPSCRingBuffer, channels: Int, inputRate: Double, outputRate: Double, inputBufferFrames: Int, maxFrames: Int = TimelineMixer.defaultMaxFrames) {
        self.ring = ring
        channelCount = max(channels, 1)
        self.inputRate = inputRate
        self.outputRate = outputRate
        targetFill = max(2 * inputBufferFrames, Int(inputRate * 0.005))
        resampler.prepare(sampleRate: outputRate, maximumOutputFrames: maxFrames, channelCount: channelCount)
        scratchFrames = Int(Double(maxFrames) * resampler.maximumSpeed) + 256
        input = PlanarBuffer(channels: channelCount, capacity: scratchFrames)
        output = PlanarBuffer(channels: channelCount, capacity: maxFrames)
        interleaved = .allocate(capacity: scratchFrames * channelCount)
        interleaved.initialize(repeating: 0, count: scratchFrames * channelCount)
    }

    deinit { interleaved.deallocate() }

    /// Produces `n` output-rate frames into `output`; returns frames produced (0 while priming
    /// or on underrun, in which case `output` holds silence).
    func pull(frames n: Int) -> Int {
        let ch = channelCount
        var fill = ring.availableToRead / ch
        if !primed {
            guard fill >= targetFill else {
                output.zero(frames: n)
                return 0
            }
            primed = true
            resampler.reset()
        }
        // Latency crept up (consumer stalled or input faster): drop the excess.
        if fill > targetFill * 6 {
            var excess = fill - targetFill
            while excess > 0 {
                let k = min(excess, scratchFrames)
                ring.read(into: interleaved, count: k * ch)
                excess -= k
            }
            fill = targetFill
        }
        let ratio = inputRate / outputRate
        let error = Double(fill - targetFill) / Double(targetFill)
        let speed = min(ratio * (1 + min(max(error * 0.002, -0.005), 0.005)), resampler.maximumSpeed)
        let need = resampler.inputFramesRequired(outputFrames: n, speed: speed)
        guard need <= fill, need <= scratchFrames else {
            primed = false
            output.zero(frames: n)
            return 0
        }
        ring.read(into: interleaved, count: need * ch)
        for c in RTRange(0, ch) {
            let dst = input[c]
            var src = UnsafePointer(interleaved + c)
            for i in RTRange(0, need) {
                dst[i] = src.pointee
                src += ch
            }
        }
        resampler.process(input: UnsafePointer(input.pointers), inputFrames: need, output: UnsafePointer(output.pointers), outputFrames: n, channelCount: ch, speed: speed)
        return n
    }
}
