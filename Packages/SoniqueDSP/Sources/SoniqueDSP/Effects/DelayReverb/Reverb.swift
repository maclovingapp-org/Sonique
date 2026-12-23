import Foundation

/// Reverb (Audacity / SoX freeverb design). Each input channel feeds a pre-delay and two
/// filter arrays whose comb lengths differ by the stereo width; stereo output mixes
/// `dry · x + ½ (wetL→w + wetR→w)` exactly as Audacity does, mono is `dry · x + wet`.
public final class Reverb: RealtimeProcessor, @unchecked Sendable {
    enum P: Int { case roomSize, preDelay, reverberance, hfDamping, toneLow, toneHigh, wetGain, dryGain, stereoWidth, wetOnly }

    static let params: [ParamSpec] = [
        ParamSpec("roomSize", "Room Size", .number(min: 0, max: 100, default: 75, unit: .percent)),
        ParamSpec("preDelay", "Pre-delay", .number(min: 0, max: 200, default: 10, unit: .milliseconds)),
        ParamSpec("reverberance", "Reverberance", .number(min: 0, max: 100, default: 50, unit: .percent)),
        ParamSpec("hfDamping", "Damping", .number(min: 0, max: 100, default: 50, unit: .percent)),
        ParamSpec("toneLow", "Tone Low", .number(min: 0, max: 100, default: 100, unit: .percent)),
        ParamSpec("toneHigh", "Tone High", .number(min: 0, max: 100, default: 100, unit: .percent)),
        ParamSpec("wetGain", "Wet Gain", .number(min: -20, max: 10, default: -1, unit: .decibels)),
        ParamSpec("dryGain", "Dry Gain", .number(min: -20, max: 10, default: -1, unit: .decibels)),
        ParamSpec("stereoWidth", "Stereo Width", .number(min: 0, max: 100, default: 100, unit: .percent)),
        ParamSpec("wetOnly", "Wet Only", .toggle(default: false)),
    ]

    /// Derived per-parameter-set values (SoX `reverb_create`).
    struct Derived {
        var scale: Double, depth: Double, feedback: Float, damping: Float, gain: Float
        var highPassHz: Double, lowPassHz: Double, preDelay: Int, dry: Float

        init(_ v: (P) -> Double, sampleRate: Double, stereo: Bool) {
            scale = v(.roomSize) / 100 * 0.9 + 0.1
            depth = stereo ? v(.stereoWidth) / 100 : 0
            let a = -1 / log(1 - 0.3)
            let b = 100 / (log(1 - 0.98) * a + 1)
            feedback = Float(1 - exp((v(.reverberance) - b) / (a * b)))
            damping = Float(v(.hfDamping) / 100 * 0.3 + 0.2)
            gain = Float(Decibels.toLinear(v(.wetGain)) * 0.015)
            highPassHz = Pitch.frequency(midiNote: 72 - v(.toneLow) / 100 * 72)
            lowPassHz = Pitch.frequency(midiNote: 72 + v(.toneHigh) / 100 * 72)
            preDelay = Int(v(.preDelay) / 1000 * sampleRate + 0.5)
            dry = v(.wetOnly) >= 0.5 ? 0 : Float(Decibels.toLinear(v(.dryGain)))
        }

        /// Frames for the tail to decay by 60 dB.
        func tailFrames(sampleRate: Double) -> Int {
            let longest = scale * sampleRate / 44_100 * (1617 + 12)
            let passes = -3 / log10(Double(max(min(feedback, 0.9999), 0.01)))
            return min(Int(longest * passes) + preDelay, Int(30 * sampleRate))
        }
    }

    private let parameters = CreativeKit.RealtimeParameters(specs: Reverb.params)
    private var arrays: UnsafeMutablePointer<CreativeKit.FilterArray>?
    private var preDelays: UnsafeMutablePointer<CreativeKit.RTDelay>?
    private var channels = 0
    private var sampleRate = 48_000.0
    private var seenGeneration = -1
    private var derived: Derived
    private let wet: UnsafeMutablePointer<Float> = .allocate(capacity: 4)

    public init(_ parameters: EffectParameters) {
        self.parameters.store(parameters)
        derived = Derived({ _ in 0 }, sampleRate: 48_000, stereo: false)
        wet.initialize(repeating: 0, count: 4)
    }

    deinit {
        release()
        wet.deallocate()
    }

    private func release() {
        if let arrays {
            for i in 0..<(2 * channels) { arrays[i].free() }
            arrays.deinitialize(count: 2 * channels)
            arrays.deallocate()
        }
        if let preDelays {
            for i in 0..<channels { preDelays[i].free() }
            preDelays.deinitialize(count: channels)
            preDelays.deallocate()
        }
        arrays = nil
        preDelays = nil
    }

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        release()
        self.sampleRate = sampleRate
        channels = max(channelCount, 1)
        let a = UnsafeMutablePointer<CreativeKit.FilterArray>.allocate(capacity: 2 * channels)
        for i in 0..<(2 * channels) { (a + i).initialize(to: CreativeKit.FilterArray(sampleRate: sampleRate)) }
        let d = UnsafeMutablePointer<CreativeKit.RTDelay>.allocate(capacity: channels)
        for i in 0..<channels { (d + i).initialize(to: CreativeKit.RTDelay(maximumDelay: Int(0.2 * sampleRate) + 2)) }
        arrays = a
        preDelays = d
        seenGeneration = -1
    }

    public func setParameters(_ parameters: EffectParameters) { self.parameters.store(parameters) }

    public func reset() {
        guard let arrays, let preDelays else { return }
        for i in 0..<(2 * channels) { arrays[i].clear() }
        for i in 0..<channels { preDelays[i].clear() }
    }

    public var tailFrames: Int {
        Derived({ parameters.value($0.rawValue) }, sampleRate: sampleRate, stereo: channels == 2).tailFrames(sampleRate: sampleRate)
    }

    private func refresh(stereo: Bool) {
        let g = parameters.generation
        guard g != seenGeneration, let arrays else { return }
        seenGeneration = g
        derived = Derived({ parameters.value($0.rawValue) }, sampleRate: sampleRate, stereo: stereo)
        for c in 0..<channels {
            for w in 0..<2 {
                arrays[2 * c + w].configure(sampleRate: sampleRate, scale: derived.scale, offset: Double(w) * derived.depth,
                                            highPassHz: derived.highPassHz, lowPassHz: derived.lowPassHz)
            }
        }
    }

    public func process(_ io: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        guard let arrays, let preDelays else { return }
        let n = min(channelCount, channels)
        let stereo = n == 2
        refresh(stereo: stereo)
        let d = derived
        for i in 0..<frameCount {
            if stereo {
                // wet[2c + w]: channel c's contribution to output side w.
                for c in 0..<2 {
                    let x = delayed(io[c][i], preDelays + c, d.preDelay)
                    wet[2 * c] = arrays[2 * c].tick(x, feedback: d.feedback, damping: d.damping) * d.gain
                    wet[2 * c + 1] = arrays[2 * c + 1].tick(x, feedback: d.feedback, damping: d.damping) * d.gain
                }
                for w in 0..<2 { io[w][i] = d.dry * io[w][i] + 0.5 * (wet[w] + wet[2 + w]) }
            } else {
                for c in 0..<n {
                    let x = delayed(io[c][i], preDelays + c, d.preDelay)
                    io[c][i] = d.dry * io[c][i] + arrays[2 * c].tick(x, feedback: d.feedback, damping: d.damping) * d.gain
                }
            }
        }
    }

    @inline(__always)
    private func delayed(_ x: Float, _ line: UnsafeMutablePointer<CreativeKit.RTDelay>, _ frames: Int) -> Float {
        line.pointee.push(x)
        return frames == 0 ? x : line.pointee.read(integer: frames + 1)
    }

    /// Decay envelope (dB over seconds) for the effect sheet.
    static func decayCurve(_ p: EffectParameters, sampleRate: Double) -> ResponseCurve {
        let d = Derived({ p.number(Reverb.params[$0.rawValue].id) }, sampleRate: sampleRate, stereo: true)
        let seconds = max(Double(d.tailFrames(sampleRate: sampleRate)) / sampleRate, 0.1)
        let loopSeconds = d.scale * (1116 + 1617) / 2 / 44_100
        let dbPerSecond = 20 * log10(Double(max(d.feedback, 0.01))) / loopSeconds
        let pre = Double(d.preDelay) / sampleRate
        let points = stride(from: 0.0, through: seconds * 1.1, by: seconds / 60).map { t -> CurvePoint in
            CurvePoint(x: t, y: t < pre ? -60 : max(dbPerSecond * (t - pre), -60))
        }
        return ResponseCurve(kind: .timeDomain, points: points, xRange: 0...(seconds * 1.1), yRange: -60...0, xLabel: "Time (s)", yLabel: "Level (dB)")
    }
}
