import Foundation

/// Phaser (Audacity semantics): a cascade of first-order all-pass stages whose coefficient is
/// swept by an exponentially-shaped cosine LFO (recomputed every 20 samples), with feedback
/// and a 0–255 dry/wet mix. The right channel's LFO runs 180° out of phase.
public final class Phaser: RealtimeProcessor, @unchecked Sendable {
    enum P: Int { case stages, dryWet, frequency, phase, depth, feedback, outputGain }
    static let maximumStages = 24
    private static let lfoShape = 4.0
    private static let lfoSkip = 20

    static let params: [ParamSpec] = [
        ParamSpec("stages", "Stages", .integer(min: 2, max: maximumStages, default: 2), help: "Even numbers give the classic notch pattern."),
        ParamSpec("dryWet", "Dry/Wet", .integer(min: 0, max: 255, default: 128)),
        ParamSpec("frequency", "LFO Frequency", .number(min: 0.001, max: 4, default: 0.4, unit: .hertz, scale: .logarithmic)),
        ParamSpec("phase", "LFO Start Phase", .number(min: 0, max: 360, default: 0, unit: .degrees)),
        ParamSpec("depth", "Depth", .integer(min: 0, max: 255, default: 100)),
        ParamSpec("feedback", "Feedback", .integer(min: -100, max: 100, default: 0, unit: .percent)),
        ParamSpec("outputGain", "Output gain", .number(min: -30, max: 30, default: -6, unit: .decibels)),
    ]

    private let parameters = CreativeKit.RealtimeParameters(specs: Phaser.params)
    private var sampleRate = 48_000.0
    private var channels = 0
    private var old: UnsafeMutablePointer<Double>?       // channels × maximumStages
    private var state: UnsafeMutablePointer<Double>?     // per channel: gain, fbout
    private var skip: UnsafeMutablePointer<Int>?
    private var lastStages = 0

    public init(_ parameters: EffectParameters) { self.parameters.store(parameters) }

    deinit { release() }

    private func release() {
        old?.deallocate()
        state?.deallocate()
        skip?.deallocate()
        old = nil
    }

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        release()
        self.sampleRate = sampleRate
        channels = max(channelCount, 1)
        old = .allocate(capacity: channels * Phaser.maximumStages)
        state = .allocate(capacity: channels * 2)
        skip = .allocate(capacity: channels)
        reset()
    }

    public func setParameters(_ parameters: EffectParameters) { self.parameters.store(parameters) }

    public func reset() {
        old?.initialize(repeating: 0, count: channels * Phaser.maximumStages)
        state?.initialize(repeating: 0, count: channels * 2)
        skip?.initialize(repeating: 0, count: channels)
        lastStages = 0
    }

    public func process(_ io: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        guard let old, let state, let skip else { return }
        func v(_ p: P) -> Double { parameters.value(p.rawValue) }
        let stages = min(max(Int(v(.stages)), 1), Phaser.maximumStages)
        let dryWet = v(.dryWet), depth = v(.depth), feedback = v(.feedback)
        let lfoStep = v(.frequency) * 2 * Double.pi / sampleRate
        let outGain = Decibels.toLinear(v(.outputGain))
        if stages > lastStages {
            for c in 0..<channels { for j in lastStages..<stages { old[c * Phaser.maximumStages + j] = 0 } }
        }
        lastStages = stages
        for c in 0..<min(channelCount, channels) {
            let buf = io[c]
            let o = old + c * Phaser.maximumStages
            let phase = v(.phase) * Double.pi / 180 + (c == 1 ? Double.pi : 0)
            var gain = state[2 * c], fbout = state[2 * c + 1]
            var count = skip[c]
            for i in 0..<frameCount {
                let input = Double(buf[i])
                var m = input + fbout * feedback / 101
                if count % Phaser.lfoSkip == 0 {
                    var g = (1 + cos(Double(count + 1) * lfoStep + phase)) / 2
                    g = expm1(g * Phaser.lfoShape) / expm1(Phaser.lfoShape)
                    gain = 1 - g / 255 * depth
                }
                count += 1
                for j in 0..<stages {
                    let tmp = o[j]
                    o[j] = gain * tmp + m
                    m = tmp - gain * o[j]
                }
                fbout = abs(m) < 1e-30 ? 0 : m
                buf[i] = Float(outGain * (m * dryWet + input * (255 - dryWet)) / 255)
            }
            state[2 * c] = gain
            state[2 * c + 1] = fbout
            skip[c] = count
        }
    }

    /// LFO sweep (all-pass coefficient over two LFO periods) for the effect sheet.
    static func lfoCurve(_ p: EffectParameters) -> ResponseCurve {
        let f = max(p.number("frequency", 0.4), 0.001), phase = p.number("phase") * Double.pi / 180, depth = p.number("depth", 100)
        let period = 2 / f
        let points = stride(from: 0.0, through: period, by: period / 128).map { t -> CurvePoint in
            var g = (1 + cos(2 * Double.pi * f * t + phase)) / 2
            g = expm1(g * lfoShape) / expm1(lfoShape)
            return CurvePoint(x: t, y: 1 - g / 255 * depth)
        }
        return ResponseCurve(kind: .shape, points: points, xRange: 0...period, yRange: -1...1, xLabel: "Time (s)", yLabel: "All-pass coefficient")
    }
}

/// Wahwah (Audacity semantics): a resonant low-pass whose cutoff follows an exponential of a
/// cosine LFO (recomputed every 30 samples); right channel 180° out of phase.
public final class Wahwah: RealtimeProcessor, @unchecked Sendable {
    enum P: Int { case frequency, phase, depth, resonance, offset, outputGain }
    private static let lfoSkip = 30

    static let params: [ParamSpec] = [
        ParamSpec("frequency", "LFO Frequency", .number(min: 0.1, max: 4, default: 1.5, unit: .hertz)),
        ParamSpec("phase", "LFO Start Phase", .number(min: 0, max: 360, default: 0, unit: .degrees)),
        ParamSpec("depth", "Depth", .number(min: 0, max: 100, default: 70, unit: .percent)),
        ParamSpec("resonance", "Resonance", .number(min: 0.1, max: 10, default: 2.5, unit: .factor)),
        ParamSpec("offset", "Wah Frequency Offset", .number(min: 0, max: 100, default: 30, unit: .percent)),
        ParamSpec("outputGain", "Output gain", .number(min: -30, max: 30, default: -6, unit: .decibels)),
    ]

    private let parameters = CreativeKit.RealtimeParameters(specs: Wahwah.params)
    private var sampleRate = 48_000.0
    private var channels = 0
    /// Per channel: xn1, xn2, yn1, yn2, b0, b1, b2, a0, a1, a2.
    private var state: UnsafeMutablePointer<Double>?
    private var skip: UnsafeMutablePointer<Int>?

    public init(_ parameters: EffectParameters) { self.parameters.store(parameters) }

    deinit {
        state?.deallocate()
        skip?.deallocate()
    }

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        state?.deallocate()
        skip?.deallocate()
        self.sampleRate = sampleRate
        channels = max(channelCount, 1)
        state = .allocate(capacity: channels * 10)
        skip = .allocate(capacity: channels)
        reset()
    }

    public func setParameters(_ parameters: EffectParameters) { self.parameters.store(parameters) }

    public func reset() {
        state?.initialize(repeating: 0, count: channels * 10)
        skip?.initialize(repeating: 0, count: channels)
    }

    public func process(_ io: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        guard let state, let skip else { return }
        func v(_ p: P) -> Double { parameters.value(p.rawValue) }
        let lfoStep = v(.frequency) * 2 * Double.pi / sampleRate
        let depth = v(.depth) / 100, offset = v(.offset) / 100, res = v(.resonance)
        let outGain = Decibels.toLinear(v(.outputGain))
        for c in 0..<min(channelCount, channels) {
            let buf = io[c]
            let s = state + 10 * c
            let phase = v(.phase) * Double.pi / 180 + (c == 1 ? Double.pi : 0)
            var count = skip[c]
            for i in 0..<frameCount {
                let input = Double(buf[i])
                if count % Wahwah.lfoSkip == 0 {
                    var f = (1 + cos(Double(count + 1) * lfoStep + phase)) / 2
                    f = f * depth * (1 - offset) + offset
                    f = exp((f - 1) * 6)
                    let omega = Double.pi * f
                    let sn = sin(omega), cs = cos(omega)
                    let alpha = sn / (2 * res)
                    s[4] = (1 - cs) / 2; s[5] = 1 - cs; s[6] = (1 - cs) / 2
                    s[7] = 1 + alpha; s[8] = -2 * cs; s[9] = 1 - alpha
                }
                count += 1
                let out = (s[4] * input + s[5] * s[0] + s[6] * s[1] - s[8] * s[2] - s[9] * s[3]) / s[7]
                s[1] = s[0]; s[0] = input
                s[3] = s[2]; s[2] = abs(out) < 1e-30 ? 0 : out
                buf[i] = Float(out * outGain)
            }
            skip[c] = count
        }
    }

    /// Wah centre frequency over two LFO periods.
    static func sweepCurve(_ p: EffectParameters, sampleRate: Double) -> ResponseCurve {
        let fr = max(p.number("frequency", 1.5), 0.1), phase = p.number("phase") * Double.pi / 180
        let depth = p.number("depth", 70) / 100, offset = p.number("offset", 30) / 100
        let period = 2 / fr
        let points = stride(from: 0.0, through: period, by: period / 128).map { t -> CurvePoint in
            var f = (1 + cos(2 * Double.pi * fr * t + phase)) / 2
            f = f * depth * (1 - offset) + offset
            return CurvePoint(x: t, y: exp((f - 1) * 6) * sampleRate / 2)
        }
        return ResponseCurve(kind: .shape, points: points, xRange: 0...period, yRange: 0...(sampleRate / 2), xLabel: "Time (s)", yLabel: "Wah frequency (Hz)")
    }
}
