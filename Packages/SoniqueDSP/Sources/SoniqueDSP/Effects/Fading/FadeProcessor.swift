import Accelerate
import Foundation

extension DynamicsKit {
    /// A gain envelope over the whole selection, g(u) with u = frame / (N − 1) ∈ [0, 1].
    ///
    /// The shared engine behind Fade In/Out, Adjustable Fade and Crossfade Tracks. The first
    /// frame is evaluated at u = 0 and the last at u = 1 exactly, so a fade-in starts at 0 and
    /// ends at unity. (Audacity's linear fades end one step short of unity; Sonique hits the
    /// endpoints exactly.)
    public class EnvelopeProcessor: OfflineProcessor {
        public private(set) var totalFrames: Int64 = 0
        private var gains: [Float] = []
        private var selectionOffset: Int64 = 0

        /// Gain at normalized position `u`; override.
        public func gain(at u: Double) -> Double { 1 }

        /// Subclasses that measure the selection first override these two.
        public var needsAnalysisPass: Bool { false }
        public func analyze(_ chunk: AudioChunk) throws {}

        public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
            totalFrames = context.selectionFrameCount ?? format.totalFrames
            selectionOffset = context.selectionFrameOffset
        }

        @inline(__always)
        public func position(_ frame: Int64) -> Double {
            totalFrames > 1 ? min(max(Double(frame + selectionOffset) / Double(totalFrames - 1), 0), 1) : 0
        }

        public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
            let n = chunk.frameCount
            guard n > 0 else { return }
            if gains.count < n { gains = [Float](repeating: 0, count: n) }
            for i in 0..<n { gains[i] = Float(gain(at: position(chunk.startFrame + Int64(i)))) }
            gains.withBase { g in
                DynamicsKit.appendCopy(chunk, into: &output) { _, buf, count in
                    vDSP_vmul(buf, 1, g, 1, buf, 1, vDSP_Length(count))
                }
            }
        }
    }
}

/// Fade In and Fade Out: linear gain from 0 to 1 (or 1 to 0) across the selection.
public final class FadeProcessor: DynamicsKit.EnvelopeProcessor {
    public let fadeIn: Bool

    public init(fadeIn: Bool) {
        self.fadeIn = fadeIn
    }

    override public func gain(at u: Double) -> Double { fadeIn ? u : 1 - u }

    static func descriptor(fadeIn: Bool) -> EffectDescriptor {
        EffectDescriptor(
            id: fadeIn ? "sonique.fadeIn" : "sonique.fadeOut",
            name: fadeIn ? "Fade In" : "Fade Out",
            category: .fading,
            summary: fadeIn ? "Linear fade from silence to full volume across the selection."
                : "Linear fade from full volume to silence across the selection.",
            params: [],
            response: { _, _ in DynamicsKit.shapeCurve { fadeIn ? $0 : 1 - $0 } },
            offline: { _ in FadeProcessor(fadeIn: fadeIn) }
        )
    }
}

/// Studio Fade Out (Audacity's `studio-fade-out.ny` idea): a smooth raised-cosine gain
/// curve combined with a low-pass sweep from 20 kHz down to 200 Hz, cross-faded in as the
/// fade progresses so the start is untouched and the tail darkens naturally.
public final class StudioFadeOutProcessor: OfflineProcessor {
    static let subBlock = 32
    private var total: Int64 = 0
    private var selectionOffset: Int64 = 0
    private var sampleRate = 48_000.0
    private var states: [[BiquadState]] = []
    private var scratch = [Float](repeating: 0, count: StudioFadeOutProcessor.subBlock)

    public init() {}

    /// Gain at normalized position u.
    public static func gain(at u: Double) -> Double { 0.5 * (1 + cos(Double.pi * min(max(u, 0), 1))) }

    /// Low-pass cutoff (Hz) at normalized position u.
    static func cutoff(at u: Double, sampleRate: Double) -> Double {
        let top = min(20_000, sampleRate * 0.45)
        return top * pow(200 / top, min(max(u, 0), 1))
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        total = context.selectionFrameCount ?? format.totalFrames
        selectionOffset = context.selectionFrameOffset
        sampleRate = format.sampleRate
        states = Array(repeating: [BiquadState(), BiquadState()], count: max(format.channelCount, 1))
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        let n = chunk.frameCount
        guard n > 0 else { return }
        let denom = Double(max(total - 1, 1))
        DynamicsKit.appendCopy(chunk, into: &output) { c, buf, count in
            let ch = min(c, states.count - 1)
            var offset = 0
            while offset < count {
                let m = min(StudioFadeOutProcessor.subBlock, count - offset)
                let u0 = Double(chunk.startFrame + selectionOffset + Int64(offset)) / denom
                let lp = BiquadCascade.butterworth(highPass: false, order: 4, frequency: StudioFadeOutProcessor.cutoff(at: u0, sampleRate: sampleRate), sampleRate: sampleRate)
                scratch.withMutableBase { s in
                    s.update(from: buf + offset, count: m)
                    states[ch][0].process(s, count: m, lp[0])
                    states[ch][1].process(s, count: m, lp[1])
                    for i in 0..<m {
                        let u = min(Double(chunk.startFrame + selectionOffset + Int64(offset + i)) / denom, 1)
                        let wet = Float(u), g = Float(StudioFadeOutProcessor.gain(at: u))
                        buf[offset + i] = g * ((1 - wet) * buf[offset + i] + wet * s[i])
                    }
                }
                offset += m
            }
        }
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.studioFadeOut",
        name: "Studio Fade Out",
        category: .fading,
        summary: "A more musical fade out: smooth curve with a gentle low-pass sweep.",
        params: [],
        response: { _, _ in DynamicsKit.shapeCurve { StudioFadeOutProcessor.gain(at: $0) } },
        offline: { _ in StudioFadeOutProcessor() }
    )
}
