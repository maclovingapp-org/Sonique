import Foundation
import Synchronization

extension DynamicsKit {
    /// A cascade of biquad sections plus an output gain, designed for one sample rate.
    public struct SectionDesign: Sendable, Hashable {
        public var sections: [BiquadCoefficients]
        /// Linear output gain.
        public var gain: Double

        public init(sections: [BiquadCoefficients], gain: Double = 1) {
            self.sections = sections
            self.gain = gain
        }

        /// Overall magnitude response in dB.
        public func magnitudeDB(at frequency: Double, sampleRate: Double) -> Double {
            sections.reduce(20 * log10(max(abs(gain), 1e-12))) { $0 + $1.magnitudeDB(at: frequency, sampleRate: sampleRate) }
        }
    }

    /// Base class for real-time effects that are a cascade of biquads (Notch, Shelf,
    /// High/Low-Pass, Bass and Treble, Classic Filters, De-hum).
    ///
    /// Coefficients are designed on the thread that calls `setParameters`/`prepare` and
    /// handed to the audio thread through a `SlotExchange`; `process` only runs the
    /// recursions (no allocation, locks or ARC traffic).
    public class SectionFilterProcessor: RealtimeProcessor, @unchecked Sendable {
        public typealias Designer = @Sendable (EffectParameters, Double) -> SectionDesign

        private let specs: [ParamSpec]
        private let design: Designer
        private let maxSections: Int
        private let config: Mutex<(parameters: EffectParameters, sampleRate: Double)>
        private let exchange = SlotExchange()
        private let coefficients: UnsafeMutablePointer<BiquadCoefficients>
        private let sectionCounts: UnsafeMutablePointer<Int>
        private let gains: UnsafeMutablePointer<Double>
        private var states: UnsafeMutablePointer<BiquadState>?
        private var preparedChannels = 0
        private var currentGain: Float = 1

        init(parameters: EffectParameters, specs: [ParamSpec], maxSections: Int, design: @escaping Designer) {
            self.specs = specs
            self.design = design
            self.maxSections = max(maxSections, 1)
            config = Mutex((parameters.normalized(for: specs), 48_000))
            coefficients = .allocate(capacity: 2 * self.maxSections)
            coefficients.initialize(repeating: .identity, count: 2 * self.maxSections)
            sectionCounts = .allocate(capacity: 2)
            sectionCounts.initialize(repeating: 0, count: 2)
            gains = .allocate(capacity: 2)
            gains.initialize(repeating: 1, count: 2)
        }

        deinit {
            coefficients.deallocate()
            sectionCounts.deallocate()
            gains.deallocate()
            states?.deallocate()
        }

        public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
            let channels = max(channelCount, 1)
            if channels != preparedChannels || states == nil {
                states?.deallocate()
                let s = UnsafeMutablePointer<BiquadState>.allocate(capacity: channels * maxSections)
                s.initialize(repeating: BiquadState(), count: channels * maxSections)
                states = s
                preparedChannels = channels
            }
            let d = config.withLock { cfg -> SectionDesign in
                cfg.sampleRate = sampleRate
                return design(cfg.parameters, sampleRate)
            }
            publish(d)
            currentGain = Float(gains[exchange.readerSlot()])
        }

        public func setParameters(_ parameters: EffectParameters) {
            let d = config.withLock { cfg -> SectionDesign in
                cfg.parameters = parameters.normalized(for: specs)
                return design(cfg.parameters, cfg.sampleRate)
            }
            publish(d)
        }

        private func publish(_ d: SectionDesign) {
            let count = min(d.sections.count, maxSections)
            exchange.write { slot in
                let base = coefficients + slot * maxSections
                for i in 0..<count { base[i] = d.sections[i] }
                sectionCounts[slot] = count
                gains[slot] = d.gain
            }
        }

        public func reset() {
            guard let states else { return }
            for i in 0..<(preparedChannels * maxSections) { states[i].reset() }
            currentGain = Float(gains[exchange.readerSlot()])
        }

        public func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
            guard let states, frameCount > 0 else { return }
            let slot = exchange.readerSlot()
            let count = sectionCounts[slot]
            let base = coefficients + slot * maxSections
            let target = Float(gains[slot])
            let start = currentGain
            for c in 0..<min(channelCount, preparedChannels) {
                let buf = channels[c]
                let st = states + c * maxSections
                for s in 0..<count { st[s].process(buf, count: frameCount, base[s]) }
                if start != target {
                    VectorOps.rampMultiply(buf, buf, frameCount, from: start, to: target)
                } else if target != 1 {
                    VectorOps.scale(buf, frameCount, by: target)
                }
            }
            currentGain = target
        }
    }
}
