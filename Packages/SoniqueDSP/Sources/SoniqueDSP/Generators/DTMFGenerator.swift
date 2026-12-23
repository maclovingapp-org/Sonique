import Accelerate
import Foundation

extension MeasureKit {
    /// DTMF keypad frequencies and Audacity's tone/silence timing.
    public enum DTMF {
        /// The (row, column) frequencies of a DTMF symbol. `0-9 A-D * #` are the standard
        /// keys; lowercase letters map to the phone keypad digit that carries them (abc → 2 …).
        public static func frequencies(for symbol: Character) -> (low: Double, high: Double)? {
            switch symbol {
            case "1": (697, 1209)
            case "2", "a", "b", "c": (697, 1336)
            case "3", "d", "e", "f": (697, 1477)
            case "A": (697, 1633)
            case "4", "g", "h", "i": (770, 1209)
            case "5", "j", "k", "l": (770, 1336)
            case "6", "m", "n", "o": (770, 1477)
            case "B": (770, 1633)
            case "7", "p", "q", "r", "s": (852, 1209)
            case "8", "t", "u", "v": (852, 1336)
            case "9", "w", "x", "y", "z": (852, 1477)
            case "C": (852, 1633)
            case "*": (941, 1209)
            case "0": (941, 1336)
            case "#": (941, 1477)
            case "D": (941, 1633)
            default: nil
            }
        }

        /// The playable symbols of `sequence` (unknown characters are dropped).
        public static func symbols(in sequence: String) -> [Character] {
            sequence.filter { frequencies(for: $0) != nil }.map { $0 }
        }

        /// Tone and silence lengths (seconds) for `toneCount` tones filling `duration`:
        /// n tones and n − 1 silences, each slot split by the duty cycle (percent).
        public static func timing(toneCount: Int, duration: Double, dutyCycle: Double) -> (tone: Double, silence: Double) {
            guard toneCount > 0 else { return (0, 0) }
            guard toneCount > 1 else { return (duration, 0) }
            let duty = min(max(dutyCycle, 0), 100) / 100
            let slot = duration / (Double(toneCount) + duty - 1)
            return (slot * duty, slot * (1 - duty))
        }
    }

    /// Generate ▸ DTMF Tones (Audacity 3.7).
    static let dtmfDescriptor = EffectDescriptor(
        id: "sonique.dtmfTones",
        name: "DTMF Tones",
        category: .generator,
        kind: .generator,
        summary: "Generates dual-tone multi-frequency (telephone keypad) tones.",
        params: [
            ParamSpec("sequence", "DTMF sequence", .text(default: "audacity"),
                      help: "0-9, A-D, * and #; lowercase letters dial their phone-keypad digit."),
            ParamSpec("amplitude", "Amplitude", .number(min: 0.001, max: 1, default: 0.8)),
            ParamSpec("dutyCycle", "Duty cycle", .number(min: 0, max: 100, default: 55, unit: .percent),
                      help: "Share of each tone+silence slot taken by the tone."),
            MeasureKit.durationParam(default: 1),
        ],
        intrinsicDuration: { p, _ in p.number("duration", 1) },
        offline: { p in
            GeneratorProcessor { setup, _ in
                DTMFSource(setup: setup, symbols: DTMF.symbols(in: p.text("sequence", "audacity")),
                           amplitude: p.number("amplitude", 0.8), dutyCycle: p.number("dutyCycle", 55))
            }
        })

    /// Renders a DTMF sequence with Audacity's sample-exact slot layout and 4 ms fades.
    final class DTMFSource: GeneratorSource {
        private struct Segment {
            let start: Int64
            let length: Int64
            let symbol: (low: Double, high: Double)?
        }

        private let segments: [Segment]
        private let sampleRate: Double
        private let amplitude: Float
        private let fadeLength: Double

        init(setup: GeneratorSetup, symbols: [Character], amplitude: Double, dutyCycle: Double) {
            sampleRate = setup.sampleRate
            self.amplitude = Float(amplitude)
            fadeLength = setup.sampleRate / 250
            let n = symbols.count
            let total = setup.totalFrames
            var list = [Segment]()
            if n > 0 {
                let timing = DTMF.timing(toneCount: n, duration: Double(total) / setup.sampleRate, dutyCycle: dutyCycle)
                var toneLen = Int64(timing.tone * setup.sampleRate)
                var silenceLen = n > 1 ? Int64(timing.silence * setup.sampleRate) : 0
                var diff = total - Int64(n) * toneLen - Int64(n - 1) * silenceLen
                while n > 1 && diff > Int64(2 * n - 1) {
                    toneLen += diff / Int64(n)
                    silenceLen += diff / Int64(n - 1)
                    diff = total - Int64(n) * toneLen - Int64(n - 1) * silenceLen
                }
                var pos: Int64 = 0
                for (i, s) in symbols.enumerated() {
                    var len = toneLen
                    if diff > 0 {
                        len += 1
                        diff -= 1
                    }
                    list.append(Segment(start: pos, length: len, symbol: DTMF.frequencies(for: s)))
                    pos += len
                    if i < n - 1 {
                        var sl = silenceLen
                        if diff > 0 {
                            sl += 1
                            diff -= 1
                        }
                        list.append(Segment(start: pos, length: sl, symbol: nil))
                        pos += sl
                    }
                }
            }
            segments = list
        }

        func render(_ out: UnsafeMutableBufferPointer<Float>, startFrame: Int64) {
            let n = out.count
            out.base.update(repeating: 0, count: n)
            let end = startFrame + Int64(n)
            for seg in segments where seg.start < end && seg.start + seg.length > startFrame {
                guard let f = seg.symbol else { continue }
                let lo = max(seg.start, startFrame)
                let hi = min(seg.start + seg.length, end)
                renderTone(f, segment: seg, from: lo, to: hi, into: out.base + Int(lo - startFrame))
            }
        }

        private func renderTone(_ f: (low: Double, high: Double), segment seg: Segment, from lo: Int64, to hi: Int64, into dst: UnsafeMutablePointer<Float>) {
            let count = Int(hi - lo)
            let fade = min(Double(seg.length), fadeLength)
            for i in 0..<count {
                let k = lo + Int64(i) - seg.start
                let t = Double(k) / sampleRate
                var v = 0.5 * (sin(2 * .pi * f.low * t) + sin(2 * .pi * f.high * t))
                if Double(k) < fade { v *= Double(k) / fade }
                let fromEnd = Double(seg.length - 1 - k)
                if fromEnd < fade { v *= fromEnd / fade }
                dst[i] = Float(v) * amplitude
            }
        }
    }
}
