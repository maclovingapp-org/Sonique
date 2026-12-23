import Foundation

/// Tremolo (Audacity's tremolo.ny): gain = (1 − w) + w · wave(φ) with w = wet / 200, so the
/// gain swings between 1 − wet% and 1. Waveforms follow Nyquist's tables (the sine is offset
/// by −90° so every shape starts at its trough at 0° phase, except the triangle which, as in
/// Nyquist, starts at zero rising).
public final class Tremolo: RealtimeProcessor, @unchecked Sendable {
    public enum Waveform: Int, CaseIterable, Sendable {
        case sine, triangle, sawtooth, inverseSawtooth, square
        public static let names = ["Sine", "Triangle", "Sawtooth", "Inverse Sawtooth", "Square"]
    }

    enum P: Int { case waveform, phase, wet, frequency }

    static let params: [ParamSpec] = [
        ParamSpec("waveform", "Waveform type", .choice(options: Waveform.names, default: 0)),
        ParamSpec("phase", "Starting phase", .integer(min: -180, max: 180, default: 0, unit: .degrees)),
        ParamSpec("wet", "Wet level", .integer(min: 1, max: 100, default: 40, unit: .percent)),
        ParamSpec("frequency", "Frequency", .number(min: 0.001, max: 1000, default: 4, unit: .hertz, scale: .logarithmic)),
    ]

    private let parameters = CreativeKit.RealtimeParameters(specs: Tremolo.params)
    private var sampleRate = 48_000.0
    /// Frames processed since reset (the LFO is a function of absolute position).
    private var position: Int64 = 0

    public init(_ parameters: EffectParameters) { self.parameters.store(parameters) }

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        self.sampleRate = sampleRate
        position = 0
    }

    public func setParameters(_ parameters: EffectParameters) { self.parameters.store(parameters) }

    public func reset() { position = 0 }

    /// Waveform value in −1…1 at cycle position `x` ∈ [0, 1).
    @inline(__always)
    static func wave(_ w: Waveform, _ x: Double) -> Double {
        switch w {
        case .sine:
            return sin(2 * Double.pi * x)
        case .triangle:
            if x < 0.25 { return 4 * x }
            if x < 0.75 { return 2 - 4 * x }
            return 4 * x - 4
        case .sawtooth:
            return x < 0.995 ? -1 + 2 * x / 0.995 : 1 - 2 * (x - 0.995) / 0.005
        case .inverseSawtooth:
            return x < 0.005 ? -1 + 2 * x / 0.005 : 1 - 2 * (x - 0.005) / 0.995
        case .square:
            if x < 0.005 { return -1 + 2 * x / 0.005 }
            if x < 0.5 { return 1 }
            if x < 0.505 { return 1 - 2 * (x - 0.5) / 0.005 }
            return -1
        }
    }

    /// Gain at time `t` seconds.
    @inline(__always)
    static func gain(_ w: Waveform, phaseDegrees: Double, wet: Double, frequency: Double, t: Double) -> Double {
        let shift = (w == .sine ? phaseDegrees - 90 : phaseDegrees) / 360
        var x = frequency * t + shift
        x -= floor(x)
        let level = wet / 200
        return (1 - level) + level * wave(w, x)
    }

    public func process(_ io: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        func v(_ p: P) -> Double { parameters.value(p.rawValue) }
        let w = Waveform(rawValue: Int(v(.waveform))) ?? .sine
        let phase = v(.phase), wet = v(.wet), f = v(.frequency)
        // Evaluate the cycle position in extended precision from the absolute frame index so
        // results do not depend on block size.
        for i in 0..<frameCount {
            let t = Double(position + Int64(i)) / sampleRate
            let g = Float(Tremolo.gain(w, phaseDegrees: phase, wet: wet, frequency: f, t: t))
            for c in 0..<channelCount { io[c][i] *= g }
        }
        position += Int64(frameCount)
    }

    /// One LFO cycle of the gain curve.
    static func shapeCurve(_ p: EffectParameters) -> ResponseCurve {
        let w = Waveform(rawValue: p.int("waveform")) ?? .sine
        let f = max(p.number("frequency", 4), 0.001)
        let points = stride(from: 0.0, through: 1.0, by: 1.0 / 200).map { x in
            CurvePoint(x: x * 360, y: gain(w, phaseDegrees: p.number("phase"), wet: p.number("wet", 40), frequency: f, t: x / f))
        }
        return ResponseCurve(kind: .shape, points: points, xRange: 0...360, yRange: 0...1, xLabel: "Cycle (°)", yLabel: "Gain")
    }
}
