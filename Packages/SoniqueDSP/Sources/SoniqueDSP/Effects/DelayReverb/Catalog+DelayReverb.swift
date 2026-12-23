import Foundation

extension EffectRegistry {
    /// Echo, Delay, Reverb.
    static let creativeDelayReverb: [EffectDescriptor] = [echo, delay, reverb]

    private static let echo = EffectDescriptor(
        id: "sonique.echo",
        name: "Echo",
        category: .delayReverb,
        summary: "Repeats the audio with decaying feedback echoes.",
        params: Echo.params,
        factoryPresets: [
            EffectPreset("Slapback", numbers: ["delay": 0.12, "decay": 0.35]),
            EffectPreset("Canyon", numbers: ["delay": 0.6, "decay": 0.55]),
            EffectPreset("Quarter Note @120 BPM", numbers: ["delay": 0.5, "decay": 0.4]),
        ],
        realtime: { Echo($0) },
        response: { p, _ in
            let delay = p.number("delay", 1), decay = p.number("decay", 0.5)
            let points = (0...12).map { k in CurvePoint(x: Double(k) * delay, y: k == 0 ? 1 : pow(decay, Double(k))) }
            return ResponseCurve(kind: .timeDomain, points: points, xRange: 0...(12 * delay), yRange: 0...1, xLabel: "Time (s)", yLabel: "Tap gain")
        }
    )

    private static let delay = EffectDescriptor(
        id: "sonique.delay",
        name: "Delay",
        category: .delayReverb,
        summary: "Configurable echoes: regular or bouncing-ball timing, level and pitch change per echo.",
        params: [
            ParamSpec("delayType", "Delay type", .choice(options: ["Regular", "Bouncing Ball", "Reverse Bouncing Ball"], default: 0)),
            ParamSpec("delayLevel", "Delay level per echo", .number(min: -30, max: 1, default: -6, unit: .decibels)),
            ParamSpec("delayTime", "Delay time", .number(min: 0, max: 5, default: 0.3, unit: .seconds)),
            ParamSpec("pitchType", "Pitch change effect", .choice(options: ["Pitch/Tempo", "Low-quality Pitch Shift", "High-quality Pitch Shift"], default: 0)),
            ParamSpec("pitchShift", "Pitch change per echo", .number(min: -2, max: 2, default: 0, unit: .semitones)),
            ParamSpec("echoes", "Number of echoes", .integer(min: 1, max: 30, default: 5)),
            ParamSpec("allowDurationChange", "Allow duration to change", .toggle(default: true)),
        ],
        factoryPresets: [
            EffectPreset("Bouncing Ball", numbers: ["delayType": 1, "delayLevel": -3, "delayTime": 1, "echoes": 12]),
            EffectPreset("Rising Echoes", numbers: ["delayType": 0, "delayLevel": -4, "delayTime": 0.25, "pitchType": 2, "pitchShift": 1, "echoes": 6]),
            EffectPreset("Tape Echo", numbers: ["delayType": 0, "delayLevel": -5, "delayTime": 0.35, "pitchType": 0, "pitchShift": -0.2, "echoes": 8]),
        ],
        changesLength: true,
        response: { p, sr in
            let d = Delay(p)
            let level = p.number("delayLevel", -6)
            var points = [CurvePoint(x: 0, y: 0)]
            for (i, t) in d.echoTimes().enumerated() { points.append(CurvePoint(x: t, y: Double(i + 1) * level)) }
            let end = max(points.last?.x ?? 1, 0.1)
            return ResponseCurve(kind: .timeDomain, points: points, xRange: 0...end, yRange: -60...0, xLabel: "Time (s)", yLabel: "Echo level (dB)")
        },
        offline: { Delay($0) }
    )

    private static func reverbPreset(_ name: String, _ v: [Double]) -> EffectPreset {
        var numbers = [String: Double]()
        for (spec, value) in zip(Reverb.params, v) { numbers[spec.id] = value }
        return EffectPreset(name, numbers: numbers)
    }

    private static let reverb = EffectDescriptor(
        id: "sonique.reverb",
        name: "Reverb",
        category: .delayReverb,
        summary: "Simulates a room, hall or plate with adjustable size, decay and tone.",
        params: Reverb.params,
        factoryPresets: [
            // Room, pre-delay, reverberance, damping, tone low, tone high, wet, dry, width, wet only.
            reverbPreset("Vocal I", [70, 20, 40, 99, 100, 50, -12, 0, 70, 0]),
            reverbPreset("Vocal II", [50, 0, 50, 99, 50, 100, -1, -1, 70, 0]),
            reverbPreset("Bathroom", [16, 8, 80, 0, 0, 100, -6, 0, 100, 0]),
            reverbPreset("Small Room Bright", [30, 10, 50, 50, 50, 100, -1, -1, 100, 0]),
            reverbPreset("Small Room Dark", [30, 10, 50, 50, 100, 0, -1, -1, 100, 0]),
            reverbPreset("Medium Room", [75, 10, 40, 50, 100, 70, -1, -1, 70, 0]),
            reverbPreset("Large Room", [85, 10, 40, 50, 100, 80, 0, -6, 90, 0]),
            reverbPreset("Church Hall", [90, 32, 60, 50, 100, 50, 0, -12, 100, 0]),
            reverbPreset("Cathedral", [90, 16, 90, 50, 100, 0, 0, -20, 100, 0]),
            reverbPreset("Plate", [55, 0, 75, 15, 70, 100, -4, -2, 100, 0]),
            reverbPreset("Spring", [22, 4, 65, 70, 35, 60, -6, 0, 40, 0]),
            reverbPreset("Acoustic", [50, 10, 75, 100, 21, 100, -14, 0, 80, 0]),
            reverbPreset("Ambience", [100, 55, 100, 50, 53, 38, 0, -10, 100, 0]),
            reverbPreset("Artificial", [81, 99, 23, 62, 16, 19, -4, 0, 100, 0]),
            reverbPreset("Clean", [50, 10, 75, 100, 55, 100, -18, 0, 75, 0]),
            reverbPreset("Modern", [50, 10, 75, 100, 55, 100, -15, 0, 75, 0]),
            reverbPreset("Dance Vocal", [90, 2, 60, 77, 30, 51, -10, 0, 100, 0]),
            reverbPreset("Modern Vocal", [66, 27, 77, 8, 0, 51, -10, 0, 68, 0]),
            reverbPreset("Voice Tail", [66, 27, 100, 8, 0, 51, -6, 0, 68, 0]),
            reverbPreset("Big Cave", [100, 55, 100, 50, 53, 38, 5, -3, 100, 0]),
        ],
        realtime: { Reverb($0) },
        response: { Reverb.decayCurve($0, sampleRate: $1) }
    )
}
