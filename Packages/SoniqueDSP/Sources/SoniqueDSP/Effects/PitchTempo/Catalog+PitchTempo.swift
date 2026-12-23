import Foundation

extension EffectRegistry {
    /// Change Pitch, Change Tempo, Change Speed and Pitch, Paulstretch, Sliding Stretch.
    static let creativePitchTempo: [EffectDescriptor] = [changePitch, changeTempo, changeSpeed, paulstretch, slidingStretch]

    private static let highQualityParam = ParamSpec(
        "highQuality", "Use high quality stretching (slow)", .toggle(default: false),
        help: "On: phase-locked phase vocoder (best for music). Off: WSOLA (fast, best for speech).")

    private static let changePitch = EffectDescriptor(
        id: "sonique.changePitch",
        name: "Change Pitch",
        category: .pitchTempo,
        summary: "Raises or lowers pitch without changing tempo.",
        params: [
            ParamSpec("specify", "Specify change as", .choice(options: ["Semitones", "Percent Change", "Frequency", "Note"], default: 0)),
            ParamSpec("semitones", "Semitones (half-steps)", .number(min: -48, max: 48, default: 0, unit: .semitones, step: 0.01), group: "Semitones"),
            ParamSpec("cents", "Cents", .number(min: -100, max: 100, default: 0, unit: .cents, step: 1), group: "Semitones"),
            ParamSpec("percent", "Percent change", .number(min: -99, max: 3000, default: 0, unit: .percent, step: 0.001), group: "Percent"),
            ParamSpec("fromHz", "From frequency", .number(min: 0, max: 20_000, default: 0, unit: .hertz, scale: .logarithmic),
                      help: "0 = detect the starting pitch from the selection.", group: "Frequency"),
            ParamSpec("toHz", "To frequency", .number(min: 0, max: 20_000, default: 0, unit: .hertz, scale: .logarithmic), group: "Frequency"),
            ParamSpec("fromNote", "From note (MIDI)", .integer(min: -1, max: 127, default: -1),
                      help: "−1 = detect the starting pitch from the selection. 69 = A4.", group: "Note"),
            ParamSpec("toNote", "To note (MIDI)", .integer(min: 0, max: 127, default: 69), group: "Note"),
            highQualityParam,
        ],
        factoryPresets: [
            EffectPreset("Octave Up", numbers: ["specify": 0, "semitones": 12]),
            EffectPreset("Octave Down", numbers: ["specify": 0, "semitones": -12]),
            EffectPreset("Perfect Fifth Up", numbers: ["specify": 0, "semitones": 7]),
            EffectPreset("Whole Tone Down", numbers: ["specify": 0, "semitones": -2]),
            EffectPreset("Chipmunk", numbers: ["specify": 0, "semitones": 8, "highQuality": 0]),
            EffectPreset("Deep Voice", numbers: ["specify": 0, "semitones": -5, "highQuality": 0]),
            EffectPreset("Tune A to 432 Hz", numbers: ["specify": 1, "percent": -1.818_18, "highQuality": 1]),
        ],
        changesLength: false,
        offline: { ChangePitch($0) }
    )

    private static let changeTempo = EffectDescriptor(
        id: "sonique.changeTempo",
        name: "Change Tempo",
        category: .pitchTempo,
        summary: "Speeds up or slows down without changing pitch.",
        params: [
            ParamSpec("specify", "Specify change as", .choice(options: ["Percent Change", "Beats per Minute", "Length"], default: 0)),
            ParamSpec("percent", "Percent change", .number(min: -95, max: 3000, default: 0, unit: .percent, step: 0.001), group: "Percent"),
            ParamSpec("fromBPM", "From BPM", .number(min: 1, max: 1000, default: 120, unit: .bpm), group: "Beats per Minute"),
            ParamSpec("toBPM", "To BPM", .number(min: 1, max: 1000, default: 120, unit: .bpm), group: "Beats per Minute"),
            ParamSpec("toLength", "To length", .number(min: 0, max: 360_000, default: 0, unit: .seconds),
                      help: "Target length of the selection; 0 = unchanged.", group: "Length"),
            highQualityParam,
        ],
        factoryPresets: [
            EffectPreset("Slow to 75 %", numbers: ["specify": 0, "percent": -25, "highQuality": 1]),
            EffectPreset("Practice Speed (half)", numbers: ["specify": 0, "percent": -50, "highQuality": 1]),
            EffectPreset("Speed Up 10 %", numbers: ["specify": 0, "percent": 10]),
            EffectPreset("Podcast 1.5×", numbers: ["specify": 0, "percent": 50]),
        ],
        changesLength: true,
        offline: { ChangeTempo($0) }
    )

    private static let changeSpeed = EffectDescriptor(
        id: "sonique.changeSpeedAndPitch",
        name: "Change Speed and Pitch",
        category: .pitchTempo,
        summary: "Changes speed by resampling, which also changes pitch (like a tape or record).",
        params: [
            ParamSpec("specify", "Specify change as", .choice(options: ["Percent Change", "Speed Multiplier", "Vinyl RPM", "Length"], default: 0)),
            ParamSpec("percent", "Percent change", .number(min: -99, max: 4900, default: 0, unit: .percent, step: 0.001), group: "Percent"),
            ParamSpec("multiplier", "Speed multiplier", .number(min: 0.01, max: 50, default: 1, unit: .factor, scale: .logarithmic, step: 0.001), group: "Multiplier"),
            ParamSpec("fromRPM", "From RPM", .choice(options: ChangeSpeedAndPitch.vinylSpeeds, default: 0), group: "Vinyl"),
            ParamSpec("toRPM", "To RPM", .choice(options: ChangeSpeedAndPitch.vinylSpeeds, default: 0), group: "Vinyl"),
            ParamSpec("toLength", "To length", .number(min: 0, max: 360_000, default: 0, unit: .seconds),
                      help: "Target length of the selection; 0 = unchanged.", group: "Length"),
        ],
        factoryPresets: [
            EffectPreset("33⅓ → 45 RPM", numbers: ["specify": 2, "fromRPM": 0, "toRPM": 1]),
            EffectPreset("45 → 33⅓ RPM", numbers: ["specify": 2, "fromRPM": 1, "toRPM": 0]),
            EffectPreset("78 → 33⅓ RPM", numbers: ["specify": 2, "fromRPM": 2, "toRPM": 0]),
            EffectPreset("Double Speed", numbers: ["specify": 1, "multiplier": 2]),
            EffectPreset("Half Speed", numbers: ["specify": 1, "multiplier": 0.5]),
        ],
        changesLength: true,
        offline: { ChangeSpeedAndPitch($0) }
    )

    private static let paulstretch = EffectDescriptor(
        id: "sonique.paulstretch",
        name: "Paulstretch",
        category: .pitchTempo,
        summary: "Extreme time-stretching for ambient textures.",
        params: [
            ParamSpec("stretchFactor", "Stretch Factor", .number(min: 1, max: 100, default: 10, unit: .factor, scale: .logarithmic, step: 0.1)),
            ParamSpec("timeResolution", "Time Resolution", .number(min: 0.001, max: 10, default: 0.25, unit: .seconds, scale: .logarithmic),
                      help: "Window length. Longer is smoother; shorter keeps more of the original rhythm."),
        ],
        factoryPresets: [
            EffectPreset("Ambient Pad (×8)", numbers: ["stretchFactor": 8, "timeResolution": 0.25]),
            EffectPreset("Frozen Moment (×50)", numbers: ["stretchFactor": 50, "timeResolution": 1]),
            EffectPreset("Gentle Blur (×2)", numbers: ["stretchFactor": 2, "timeResolution": 0.1]),
        ],
        changesLength: true,
        offline: { Paulstretch(stretch: $0.number("stretchFactor", 10), timeResolution: $0.number("timeResolution", 0.25)) }
    )

    private static let slidingStretch = EffectDescriptor(
        id: "sonique.slidingStretch",
        name: "Sliding Stretch",
        category: .pitchTempo,
        summary: "Tempo and pitch that glide from initial to final values across the selection.",
        params: [
            ParamSpec("tempoStart", "Initial Tempo Change", .number(min: -90, max: 500, default: 0, unit: .percent), group: "Tempo"),
            ParamSpec("tempoEnd", "Final Tempo Change", .number(min: -90, max: 500, default: 0, unit: .percent), group: "Tempo"),
            ParamSpec("pitchUnit", "Pitch shift in", .choice(options: ["Semitones", "Percent"], default: 0), group: "Pitch"),
            ParamSpec("pitchStart", "Initial Pitch Shift", .number(min: -12, max: 12, default: 0, unit: .semitones), group: "Pitch"),
            ParamSpec("pitchEnd", "Final Pitch Shift", .number(min: -12, max: 12, default: 0, unit: .semitones), group: "Pitch"),
            ParamSpec("pitchStartPercent", "Initial Pitch Shift (%)", .number(min: -50, max: 100, default: 0, unit: .percent), group: "Pitch"),
            ParamSpec("pitchEndPercent", "Final Pitch Shift (%)", .number(min: -50, max: 100, default: 0, unit: .percent), group: "Pitch"),
        ],
        factoryPresets: [
            EffectPreset("Tape Stop", numbers: ["tempoStart": 0, "tempoEnd": -85, "pitchStart": 0, "pitchEnd": -12]),
            EffectPreset("Accelerando", numbers: ["tempoStart": 0, "tempoEnd": 50]),
            EffectPreset("Rising Pitch", numbers: ["pitchStart": 0, "pitchEnd": 12]),
        ],
        changesLength: true,
        response: { p, _ in
            let s = SlidingStretch(p)
            let pts = stride(from: 0.0, through: 1.0, by: 0.05).map { CurvePoint(x: $0 * 100, y: (s.ratios(at: $0).tempo - 1) * 100) }
            return ResponseCurve(kind: .shape, points: pts, xRange: 0...100, yRange: -100...500, xLabel: "Position (%)", yLabel: "Tempo change (%)")
        },
        offline: { SlidingStretch($0) }
    )
}
