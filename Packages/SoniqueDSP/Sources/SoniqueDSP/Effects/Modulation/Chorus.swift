import Foundation

extension CreativeKit {
    /// Shared engine for modulated-delay effects (Chorus, Flanger): per channel one delay line
    /// read by `voices` taps whose delays follow sine LFOs spread in phase across voices and
    /// channels. The LFO is a function of the absolute frame index, so output is independent
    /// of block size.
    final class ModulatedDelay: @unchecked Sendable {
        private var lines: UnsafeMutablePointer<RTDelay>?
        private var channels = 0
        private(set) var sampleRate = 48_000.0
        private var position: Int64 = 0

        deinit { release() }

        private func release() {
            guard let lines else { return }
            for c in 0..<channels { lines[c].free() }
            lines.deinitialize(count: channels)
            lines.deallocate()
            self.lines = nil
        }

        func prepare(sampleRate: Double, channelCount: Int, maximumDelayMs: Double) {
            release()
            self.sampleRate = sampleRate
            channels = max(channelCount, 1)
            let l = UnsafeMutablePointer<RTDelay>.allocate(capacity: channels)
            for c in 0..<channels { (l + c).initialize(to: RTDelay(maximumDelay: Int(maximumDelayMs / 1000 * sampleRate) + 4)) }
            lines = l
            position = 0
        }

        func reset() {
            guard let lines else { return }
            for c in 0..<channels { lines[c].clear() }
            position = 0
        }

        /// - Parameters:
        ///   - baseMs/depthMs: centre delay and sweep; `unipolar` sweeps base…base+depth
        ///     (flanger) instead of base ± depth (chorus).
        ///   - channelPhase: LFO offset (cycles) added per channel.
        @inline(__always)
        func process(_ io: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int,
                     voices: Int, rate: Double, baseMs: Double, depthMs: Double, unipolar: Bool,
                     feedback: Float, mix: Float, channelPhase: Double) {
            guard let lines else { return }
            let perMs = sampleRate / 1000
            let n = max(voices, 1)
            for c in 0..<min(channelCount, channels) {
                let buf = io[c]
                for i in 0..<frameCount {
                    let t = Double(position + Int64(i)) / sampleRate
                    var wet: Float = 0
                    for v in 0..<n {
                        var x = rate * t + Double(v) / Double(n) + Double(c) * channelPhase
                        x -= floor(x)
                        let s = sin(2 * Double.pi * x)
                        let ms = unipolar ? baseMs + depthMs * (1 + s) / 2 : baseMs + depthMs * s
                        wet += lines[c].read(max(ms * perMs, 1))
                    }
                    wet /= Float(n)
                    let dry = buf[i]
                    var fed = dry + feedback * wet
                    if abs(fed) < 1e-30 { fed = 0 }
                    lines[c].push(fed)
                    buf[i] = (1 - mix) * dry + mix * wet
                }
            }
            position += Int64(frameCount)
        }
    }
}

/// Chorus (Sonique extra): several slowly modulated delay taps thicken the sound.
public final class Chorus: RealtimeProcessor, @unchecked Sendable {
    enum P: Int { case voices, rate, depth, delay, mix, feedback }

    static let params: [ParamSpec] = [
        ParamSpec("voices", "Voices", .integer(min: 1, max: 6, default: 3)),
        ParamSpec("rate", "Rate", .number(min: 0.05, max: 5, default: 0.8, unit: .hertz, scale: .logarithmic)),
        ParamSpec("depth", "Depth", .number(min: 0, max: 20, default: 3, unit: .milliseconds)),
        ParamSpec("delay", "Delay", .number(min: 1, max: 50, default: 20, unit: .milliseconds)),
        ParamSpec("mix", "Mix", .number(min: 0, max: 100, default: 50, unit: .percent)),
        ParamSpec("feedback", "Feedback", .number(min: -90, max: 90, default: 0, unit: .percent)),
    ]

    private let parameters = CreativeKit.RealtimeParameters(specs: Chorus.params)
    private let engine = CreativeKit.ModulatedDelay()

    public init(_ parameters: EffectParameters) { self.parameters.store(parameters) }

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        engine.prepare(sampleRate: sampleRate, channelCount: channelCount, maximumDelayMs: 75)
    }

    public func setParameters(_ parameters: EffectParameters) { self.parameters.store(parameters) }

    public func reset() { engine.reset() }

    public var tailFrames: Int { Int(0.08 * engine.sampleRate) }

    public func process(_ io: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        func v(_ p: P) -> Double { parameters.value(p.rawValue) }
        engine.process(io, channelCount: channelCount, frameCount: frameCount, voices: Int(v(.voices)), rate: v(.rate),
                       baseMs: v(.delay), depthMs: min(v(.depth), v(.delay) - 0.1), unipolar: false,
                       feedback: Float(v(.feedback) / 100), mix: Float(v(.mix) / 100), channelPhase: 0.25)
    }
}

/// Flanger (Sonique extra): one short, swept delay with feedback — the jet-plane comb sweep.
public final class Flanger: RealtimeProcessor, @unchecked Sendable {
    enum P: Int { case delay, depth, rate, feedback, mix }

    static let params: [ParamSpec] = [
        ParamSpec("delay", "Delay", .number(min: 0.1, max: 10, default: 1, unit: .milliseconds)),
        ParamSpec("depth", "Depth", .number(min: 0, max: 10, default: 2, unit: .milliseconds)),
        ParamSpec("rate", "Rate", .number(min: 0.05, max: 5, default: 0.25, unit: .hertz, scale: .logarithmic)),
        ParamSpec("feedback", "Feedback", .number(min: -95, max: 95, default: 50, unit: .percent)),
        ParamSpec("mix", "Mix", .number(min: 0, max: 100, default: 50, unit: .percent)),
    ]

    private let parameters = CreativeKit.RealtimeParameters(specs: Flanger.params)
    private let engine = CreativeKit.ModulatedDelay()

    public init(_ parameters: EffectParameters) { self.parameters.store(parameters) }

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        engine.prepare(sampleRate: sampleRate, channelCount: channelCount, maximumDelayMs: 25)
    }

    public func setParameters(_ parameters: EffectParameters) { self.parameters.store(parameters) }

    public func reset() { engine.reset() }

    public var tailFrames: Int { Int(0.25 * engine.sampleRate) }

    public func process(_ io: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        func v(_ p: P) -> Double { parameters.value(p.rawValue) }
        engine.process(io, channelCount: channelCount, frameCount: frameCount, voices: 1, rate: v(.rate),
                       baseMs: v(.delay), depthMs: v(.depth), unipolar: true,
                       feedback: Float(v(.feedback) / 100), mix: Float(v(.mix) / 100), channelPhase: 0.25)
    }

    /// Delay sweep over two LFO periods.
    static func sweepCurve(_ p: EffectParameters) -> ResponseCurve {
        let rate = max(p.number("rate", 0.25), 0.05), base = p.number("delay", 1), depth = p.number("depth", 2)
        let period = 2 / rate
        let points = stride(from: 0.0, through: period, by: period / 128).map { t in
            CurvePoint(x: t, y: base + depth * (1 + sin(2 * Double.pi * rate * t)) / 2)
        }
        return ResponseCurve(kind: .shape, points: points, xRange: 0...period, yRange: 0...20, xLabel: "Time (s)", yLabel: "Delay (ms)")
    }
}
