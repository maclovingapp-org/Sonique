import Foundation
import os

/// Shared measurement, generation and analysis helpers used by Sonique's generators and
/// analyzers (Tone, Noise, Plot Spectrum, Contrast, Stereo Analysis, …).
public enum MeasureKit {}

extension MeasureKit {
    static let logger = Logger(subsystem: "com.macloving.sonique", category: "MeasureKit")
    static let signposter = OSSignposter(subsystem: "com.macloving.sonique", category: "MeasureKit")

    /// Errors a generator or analyzer can raise while preparing.
    public enum GenerationError: LocalizedError, Sendable, Hashable {
        /// Sample Data Import met a token that is not a number.
        case invalidSampleData(token: String, index: Int)

        public var errorDescription: String? {
            switch self {
            case let .invalidSampleData(token, index):
                "Sample data item \(index + 1) (\"\(token)\") is not a number."
            }
        }
    }

    /// Everything a generator source needs to know about the region it fills.
    struct GeneratorSetup {
        let sampleRate: Double
        let totalFrames: Int64
        let channelCount: Int
        let context: EffectContext

        var duration: Double { Double(totalFrames) / sampleRate }
    }

    /// A sequential mono signal source. `render` is called with consecutive, non-overlapping
    /// ranges starting at frame 0 of the generated region.
    protocol GeneratorSource: AnyObject {
        func render(_ out: UnsafeMutableBufferPointer<Float>, startFrame: Int64)
    }

    /// Adapts a `GeneratorSource` to the offline contract: ignores the (zero-filled) input and
    /// writes exactly `chunk.frameCount` generated frames per channel for every chunk.
    ///
    /// By default one source is rendered and copied to every channel; `independentChannels`
    /// creates one source per channel (decorrelated noise).
    final class GeneratorProcessor: OfflineProcessor {
        typealias Factory = (_ setup: GeneratorSetup, _ channel: Int) throws -> any GeneratorSource

        private let factory: Factory
        private let independentChannels: Bool
        private var sources: [any GeneratorSource] = []
        private var scratch: [Float] = []
        private var position: Int64 = 0

        init(independentChannels: Bool = false, _ factory: @escaping Factory) {
            self.factory = factory
            self.independentChannels = independentChannels
        }

        func prepare(format: AudioFormatInfo, context: EffectContext) throws {
            let setup = GeneratorSetup(
                sampleRate: format.sampleRate,
                totalFrames: max(format.totalFrames, 0),
                channelCount: max(format.channelCount, 1),
                context: context)
            let count = independentChannels ? setup.channelCount : 1
            sources = try (0..<count).map { try factory(setup, $0) }
            position = 0
        }

        func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
            let n = chunk.frameCount
            guard n > 0, !sources.isEmpty else { return }
            let start = position
            if independentChannels {
                let sources = self.sources
                output.appendFrames(count: n) { c, buffer in
                    sources[min(c, sources.count - 1)].render(buffer, startFrame: start)
                }
            } else {
                if scratch.count < n { scratch = [Float](repeating: 0, count: n) }
                let source = sources[0]
                scratch.withUnsafeMutableBufferPointer { buf in
                    source.render(UnsafeMutableBufferPointer(rebasing: buf[0..<n]), startFrame: start)
                }
                scratch.withBase { src in
                    output.appendFrames(count: n) { _, buffer in buffer.base.update(from: src, count: n) }
                }
            }
            position += Int64(n)
        }
    }

    /// Writes a precomputed sound (a "one-shot" sample) into `out`, which covers frames
    /// `[outStart, outStart + out.count)`, when the sound starts at `onset`.
    static func mix(_ sound: [Float], at onset: Int64, gain: Float = 1, into out: UnsafeMutableBufferPointer<Float>, outStart: Int64) {
        let soundEnd = onset + Int64(sound.count)
        let lo = max(onset, outStart)
        let hi = min(soundEnd, outStart + Int64(out.count))
        guard hi > lo else { return }
        sound.withBase { src in
            VectorOps.mixAdd(src + Int(lo - onset), into: out.base + Int(lo - outStart), Int(hi - lo), gain: gain)
        }
    }
}

extension MeasureKit {
    /// The generator "Duration" control (seconds) used by generators with an inherent length.
    static func durationParam(default value: Double, max: Double = 3600, help: String = "Length of the generated audio.") -> ParamSpec {
        ParamSpec("duration", "Duration", .number(min: 0.001, max: max, default: value, unit: .seconds), help: help)
    }
}
