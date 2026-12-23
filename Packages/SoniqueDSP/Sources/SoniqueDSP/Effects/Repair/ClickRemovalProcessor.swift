import Foundation

/// Click Removal (Audacity's `ClickRemoval.cpp`): finds short bursts whose power exceeds
/// the surrounding ~2048-sample mean power by `threshold / 10` and replaces them with a
/// straight line, testing spike widths from about 4 up to "Max spike width".
///
/// Processing follows Audacity exactly: independent blocks (a multiple of the 8192-sample
/// window), each scanned by half-overlapping windows; a final remainder of half a window or
/// less is left untouched.
public final class ClickRemovalProcessor: OfflineProcessor {
    static let windowSize = 8192
    static let blockSize = 8192 * 32
    static let separation = 2049

    static let specs: [ParamSpec] = [
        ParamSpec("threshold", "Threshold (lower is more sensitive)", .integer(min: 0, max: 900, default: 200)),
        ParamSpec("width", "Max Spike Width (higher is more sensitive)", .integer(min: 0, max: 40, default: 20, unit: .samples)),
    ]

    private let threshold: Int
    private let width: Int
    private var blocks: [[Float]] = []
    private var fill = 0
    private var msSeq = [Float](repeating: 0, count: ClickRemovalProcessor.windowSize)
    private var squares = [Float](repeating: 0, count: ClickRemovalProcessor.windowSize)
    private var window = [Float](repeating: 0, count: ClickRemovalProcessor.windowSize)
    /// Whether any click was repaired.
    public private(set) var didRepair = false

    public init(parameters: EffectParameters) {
        let p = parameters.normalized(for: ClickRemovalProcessor.specs)
        threshold = p.int("threshold", 200)
        width = p.int("width", 20)
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        guard format.totalFrames > Int64(ClickRemovalProcessor.windowSize / 2) else {
            throw DynamicsKit.EffectError.selectionTooShort(minimumFrames: ClickRemovalProcessor.windowSize / 2 + 1)
        }
        blocks = (0..<max(format.channelCount, 1)).map { _ in [Float](repeating: 0, count: ClickRemovalProcessor.blockSize) }
        fill = 0
        didRepair = false
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        var pos = 0
        while pos < chunk.frameCount {
            let n = min(ClickRemovalProcessor.blockSize - fill, chunk.frameCount - pos)
            for c in blocks.indices {
                let src = chunk.channels[min(c, chunk.channels.count - 1)]
                blocks[c].withMutableBase { (($0 + fill)).update(from: src.base + pos, count: n) }
            }
            fill += n
            pos += n
            if fill == ClickRemovalProcessor.blockSize { flushBlock(into: &output) }
        }
    }

    public func finish(into output: inout AudioOutput) throws {
        if fill > 0 { flushBlock(into: &output) }
    }

    private func flushBlock(into output: inout AudioOutput) {
        let len = fill
        let half = ClickRemovalProcessor.windowSize / 2
        for c in blocks.indices {
            if len > half {
                var i = 0
                while i + half < len {
                    let copy = min(ClickRemovalProcessor.windowSize, len - i)
                    blocks[c].withMutableBase { b in
                        window.withMutableBase { w in
                            w.update(from: b + i, count: copy)
                            (w + copy).update(repeating: 0, count: ClickRemovalProcessor.windowSize - copy)
                            if removeClicks(w, ClickRemovalProcessor.windowSize) { didRepair = true }
                            (b + i).update(from: w, count: copy)
                        }
                    }
                    i += half
                }
            }
            blocks[c].withBase { output.append(channel: c, UnsafeBufferPointer(start: $0, count: len)) }
        }
        fill = 0
    }

    /// Audacity's `RemoveClicks` on one window, in place.
    private func removeClicks(_ buffer: UnsafeMutablePointer<Float>, _ len: Int) -> Bool {
        var result = false
        var left = 0
        var sep = ClickRemovalProcessor.separation
        let s2 = sep / 2
        return squares.withMutableBase { b2 in
            msSeq.withMutableBase { ms in
                for i in 0..<len { b2[i] = buffer[i] * buffer[i] }
                ms.update(from: b2, count: len)
                // Running sums by repeated doubling (sep truncated to a power of two).
                var i = 1
                while i < sep {
                    for j in 0..<(len - i) { ms[j] += ms[j + i] }
                    i *= 2
                }
                sep = i
                for j in 0..<(len - sep) { ms[j] /= Float(sep) }
                var wrc = width / 4
                while wrc >= 1 {
                    let ww = width / wrc
                    for i in 0..<(len - sep) {
                        var msw: Float = 0
                        for j in 0..<ww { msw += b2[i + s2 + j] }
                        msw /= Float(ww)
                        if msw >= Float(threshold) * ms[i] / 10 {
                            if left == 0 { left = i + s2 }
                        } else if left != 0 {
                            if i - left + s2 <= ww * 2 {
                                let right = i + ww + s2
                                let lv = buffer[left], rv = buffer[right]
                                let span = Float(right - left)
                                for j in left..<right {
                                    result = true
                                    buffer[j] = (rv * Float(j - left) + lv * Float(right - j)) / span
                                    b2[j] = buffer[j] * buffer[j]
                                }
                            }
                            left = 0
                        }
                    }
                    wrc /= 2
                }
                return result
            }
        }
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.clickRemoval",
        name: "Click Removal",
        category: .noiseRepair,
        summary: "Removes clicks and pops from vinyl or tape transfers.",
        params: specs,
        factoryPresets: [
            EffectPreset("Default", numbers: ["threshold": 200, "width": 20]),
            EffectPreset("Light Crackle", numbers: ["threshold": 300, "width": 10]),
            EffectPreset("Heavy Clicks", numbers: ["threshold": 100, "width": 40]),
        ],
        offline: { ClickRemovalProcessor(parameters: $0) }
    )
}
