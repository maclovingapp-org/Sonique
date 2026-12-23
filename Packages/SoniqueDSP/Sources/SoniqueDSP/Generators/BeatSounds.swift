import Foundation

extension MeasureKit {
    /// The procedurally synthesized beat sounds of Rhythm Track and Metronome Track.
    public enum BeatSound: Int, CaseIterable, Sendable {
        case metronomeTick, pingShort, pingLong, cowbell, resonantNoise, noiseClick, dripShort, dripLong

        /// Display names as in Audacity's Rhythm Track "Beat sound" menu.
        public static let names = [
            "Metronome Tick", "Ping (short)", "Ping (long)", "Cowbell",
            "Resonant Noise", "Noise Click", "Drip (short)", "Drip (long)",
        ]

        /// Length of the one-shot sound in seconds.
        var length: Double {
            switch self {
            case .metronomeTick: 0.03
            case .pingShort: 0.1
            case .pingLong: 0.6
            case .cowbell: 0.35
            case .resonantNoise: 0.2
            case .noiseClick: 0.012
            case .dripShort: 0.08
            case .dripLong: 0.25
            }
        }

        /// Synthesizes the sound at `frequency` (Hz), normalized to a peak of 1.
        ///
        /// Every sound starts at its first sample (no pre-delay), so beat onsets land exactly on
        /// the computed sample positions.
        public func synthesize(frequency f: Double, sampleRate sr: Double) -> [Float] {
            let n = max(Int(length * sr), 1)
            var random = FastRandom(seed: 0xB0B5_1234 &+ UInt64(rawValue))
            var out = [Float](repeating: 0, count: n)
            let w = 2 * Double.pi * f / sr
            switch self {
            case .metronomeTick:
                for i in 0..<n {
                    let t = Double(i) / sr
                    out[i] = Float(0.6 * sin(w * Double(i)) * exp(-t / 0.005) + 0.4 * Double(random.bipolar()) * exp(-t / 0.001))
                }
            case .pingShort, .pingLong:
                let tau = self == .pingShort ? 0.02 : 0.12
                let attack = 0.0005 * sr
                for i in 0..<n {
                    let t = Double(i) / sr
                    let a = min(Double(i + 1) / attack, 1)
                    out[i] = Float(a * sin(w * Double(i)) * exp(-t / tau))
                }
            case .cowbell:
                // Two detuned square-ish partials (fundamental + third harmonic), like an 808 bell.
                for i in 0..<n {
                    let t = Double(i) / sr
                    let x = Double(i)
                    let p1 = sin(w * x) + sin(3 * w * x) / 3
                    let p2 = sin(1.48 * w * x) + sin(4.44 * w * x) / 3
                    let env = 0.6 * exp(-t / 0.015) + 0.4 * exp(-t / 0.1)
                    out[i] = Float((p1 + p2) * env)
                }
            case .resonantNoise:
                var state = BiquadState()
                let c = BiquadCoefficients.design(.bandPass, frequency: f, sampleRate: sr, q: 25)
                for i in 0..<n {
                    let t = Double(i) / sr
                    let x = state.tick(Double(random.bipolar()), c)
                    out[i] = Float(x * exp(-t / 0.05))
                }
            case .noiseClick:
                var previous: Float = 0
                for i in 0..<n {
                    let t = Double(i) / sr
                    let white = random.bipolar()
                    out[i] = (white - 0.7 * previous) * Float(exp(-t / 0.002))
                    previous = white
                }
            case .dripShort, .dripLong:
                let (tau, rise) = self == .dripShort ? (0.02, 0.03) : (0.06, 0.08)
                var phase = 0.0
                for i in 0..<n {
                    let t = Double(i) / sr
                    let a = min(Double(i + 1) / (0.0005 * sr), 1)
                    out[i] = Float(a * sin(phase) * exp(-t / tau))
                    phase += w * min(pow(2, t / rise), 4)
                }
            }
            // 2 ms fade at the end so a truncated tail never clicks, then peak-normalize.
            let fade = min(Int(0.002 * sr), n)
            for i in 0..<fade { out[n - 1 - i] *= Float(i) / Float(max(fade, 1)) }
            let peak = VectorOps.peak(out, n)
            if peak > 0 { VectorOps.scale(&out, n, by: 1 / peak) }
            return out
        }
    }

    /// Beat onset positions of a rhythm: evenly spaced beats with optional swing and offset.
    struct RhythmLayout {
        let sampleRate: Double
        let beatLength: Double          // seconds
        let beatsPerBar: Int
        let beatCount: Int
        /// −1…1; odd beats move by swing × beat / 3 (1 = triplet swing).
        let swing: Double
        let offset: Double              // seconds

        init(sampleRate: Double, tempo: Double, beatsPerBar: Int, beatCount: Int, swing: Double, offset: Double) {
            self.sampleRate = sampleRate
            beatLength = 60 / min(max(tempo, 1), 1000)
            self.beatsPerBar = max(beatsPerBar, 1)
            self.beatCount = max(beatCount, 0)
            self.swing = min(max(swing, -1), 1)
            self.offset = max(offset, 0)
        }

        /// Onset time (seconds) of beat `k`.
        func time(ofBeat k: Int) -> Double {
            var t = offset + Double(k) * beatLength
            if k % 2 == 1 { t += swing * beatLength / 3 }
            return t
        }

        /// Onset frame of beat `k`.
        func frame(ofBeat k: Int) -> Int64 { Int64((time(ofBeat: k) * sampleRate).rounded()) }

        /// Downbeats (first beat of each bar) are strong.
        func isStrong(_ k: Int) -> Bool { k % beatsPerBar == 0 }

        /// Length of the whole pattern: offset plus every beat slot.
        var duration: Double { offset + Double(beatCount) * beatLength }

        /// Beats whose sound (of `soundFrames` length) may overlap `[start, end)`.
        func beats(overlapping start: Int64, _ end: Int64, soundFrames: Int) -> ClosedRange<Int>? {
            guard beatCount > 0 else { return nil }
            let beatFrames = beatLength * sampleRate
            let offsetFrames = offset * sampleRate
            let lo = Int(((Double(start - Int64(soundFrames)) - offsetFrames) / beatFrames).rounded(.down)) - 1
            let hi = Int(((Double(end) - offsetFrames) / beatFrames).rounded(.up)) + 1
            let a = max(lo, 0), b = min(hi, beatCount - 1)
            return a <= b ? a...b : nil
        }
    }

    /// Mixes strong/weak one-shot sounds at the onsets of a `RhythmLayout`.
    final class RhythmSource: GeneratorSource {
        private let layout: RhythmLayout
        private let strong: [Float]
        private let weak: [Float]
        private let strongGain: Float
        private let weakGain: Float

        init(layout: RhythmLayout, sound: BeatSound, strongPitch: Double, weakPitch: Double, strongGain: Float, weakGain: Float) {
            self.layout = layout
            strong = sound.synthesize(frequency: Pitch.frequency(midiNote: strongPitch), sampleRate: layout.sampleRate)
            weak = sound.synthesize(frequency: Pitch.frequency(midiNote: weakPitch), sampleRate: layout.sampleRate)
            self.strongGain = strongGain
            self.weakGain = weakGain
        }

        func render(_ out: UnsafeMutableBufferPointer<Float>, startFrame: Int64) {
            out.base.update(repeating: 0, count: out.count)
            let end = startFrame + Int64(out.count)
            let longest = max(strong.count, weak.count)
            guard let range = layout.beats(overlapping: startFrame, end, soundFrames: longest) else { return }
            for k in range {
                let isStrong = layout.isStrong(k)
                MeasureKit.mix(isStrong ? strong : weak, at: layout.frame(ofBeat: k), gain: isStrong ? strongGain : weakGain, into: out, outStart: startFrame)
            }
        }
    }
}
