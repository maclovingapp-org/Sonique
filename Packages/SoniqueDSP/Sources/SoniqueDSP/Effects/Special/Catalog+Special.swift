import Foundation

extension EffectRegistry {
    /// Invert, Repeat, Reverse, Truncate Silence, Stereo Widener, Gain Staging.
    static let creativeSpecial: [EffectDescriptor] = [invert, repeatEffect, reverse, truncateSilence, stereoWidener, gainStaging]

    private static let invert = EffectDescriptor(
        id: "sonique.invert",
        name: "Invert",
        category: .special,
        summary: "Flips the waveform upside down (polarity inversion).",
        params: [],
        offline: { _ in Invert() }
    )

    private static let repeatEffect = EffectDescriptor(
        id: "sonique.repeat",
        name: "Repeat",
        category: .special,
        summary: "Repeats the selection a number of times.",
        params: [ParamSpec("count", "Repeats", .integer(min: 1, max: 1000, default: 1), help: "Number of copies added after the selection.")],
        factoryPresets: [EffectPreset("Twice", numbers: ["count": 1]), EffectPreset("Four Times", numbers: ["count": 3])],
        changesLength: true,
        offline: { Repeat(count: $0.int("count", 1)) }
    )

    private static let reverse = EffectDescriptor(
        id: "sonique.reverse",
        name: "Reverse",
        category: .special,
        summary: "Plays the selection backwards.",
        params: [],
        offline: { _ in Reverse() }
    )

    private static let truncateSilence = EffectDescriptor(
        id: "sonique.truncateSilence",
        name: "Truncate Silence",
        category: .special,
        summary: "Shortens silent passages longer than a minimum duration.",
        params: [
            ParamSpec("threshold", "Threshold", .number(min: -80, max: -20, default: -20, unit: .decibels), group: "Detect Silence"),
            ParamSpec("minimum", "Duration", .number(min: 0.001, max: 10_000, default: 0.5, unit: .seconds, scale: .logarithmic), group: "Detect Silence"),
            ParamSpec("action", "Action", .choice(options: ["Truncate Detected Silence", "Compress Excess Silence"], default: 0), group: "Action"),
            ParamSpec("truncateTo", "Truncate to", .number(min: 0, max: 10_000, default: 0.5, unit: .seconds), group: "Action"),
            ParamSpec("compress", "Compress to", .number(min: 0, max: 99.9, default: 50, unit: .percent), group: "Action"),
            ParamSpec("independent", "Truncate tracks independently", .toggle(default: false), group: "Action"),
        ],
        factoryPresets: [
            EffectPreset("Tighten Speech", numbers: ["threshold": -40, "minimum": 0.4, "action": 0, "truncateTo": 0.3]),
            EffectPreset("Remove Long Pauses", numbers: ["threshold": -45, "minimum": 1.5, "action": 0, "truncateTo": 0.75]),
            EffectPreset("Halve Gaps", numbers: ["threshold": -40, "minimum": 0.25, "action": 1, "compress": 50]),
        ],
        changesLength: true,
        offline: { TruncateSilence($0) }
    )

    private static let stereoWidener = EffectDescriptor(
        id: "sonique.stereoWidener",
        name: "Stereo Widener",
        category: .special,
        summary: "Widens or narrows the stereo image with mono-safe bass.",
        params: StereoWidener.params,
        factoryPresets: [
            EffectPreset("Subtle Width", numbers: ["width": 125, "balance": 0, "bassMono": 120]),
            EffectPreset("Extra Wide", numbers: ["width": 180, "balance": 10, "bassMono": 150]),
            EffectPreset("Mono", numbers: ["width": 0, "balance": 0, "bassMono": 0]),
        ],
        realtime: { StereoWidener($0) }
    )

    private static let gainStaging = EffectDescriptor(
        id: "sonique.gainStaging",
        name: "Volume Check",
        category: .special,
        summary: "Measures peak, RMS, loudness and headroom, then applies the suggested volume change.",
        params: [
            ParamSpec("reference", "Reference", .choice(options: ["Integrated loudness (LUFS)", "RMS (dBFS)", "Peak (dBFS)"], default: 0)),
            ParamSpec("target", "Target level", .number(min: -40, max: 0, default: -18, unit: .decibels)),
            ParamSpec("ceiling", "Peak ceiling", .number(min: -12, max: 0, default: -1, unit: .decibels)),
        ],
        factoryPresets: [
            EffectPreset("Mix Bus (−18 LUFS)", numbers: ["reference": 0, "target": -18, "ceiling": -6]),
            EffectPreset("Podcast (−16 LUFS)", numbers: ["reference": 0, "target": -16, "ceiling": -1]),
            EffectPreset("Tracking (−18 dBFS RMS)", numbers: ["reference": 1, "target": -18, "ceiling": -6]),
        ],
        offline: { GainStaging($0) }
    )
}
