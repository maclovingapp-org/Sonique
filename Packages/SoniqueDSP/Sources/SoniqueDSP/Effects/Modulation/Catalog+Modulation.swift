import Foundation

extension EffectRegistry {
    /// Distortion, Phaser, Wahwah, Tremolo, Vocoder, Chorus, Flanger.
    static let creativeModulation: [EffectDescriptor] = [distortion, phaser, wahwah, tremolo, vocoder, chorus, flanger]

    private static func distortionPreset(_ name: String, _ v: [Double]) -> EffectPreset {
        let ids = ["type", "dcBlock", "threshold", "noiseFloor", "param1", "param2", "repeats"]
        return EffectPreset(name, numbers: Dictionary(uniqueKeysWithValues: zip(ids, v)))
    }

    private static let distortion = EffectDescriptor(
        id: "sonique.distortion",
        name: "Distortion",
        category: .distortionModulation,
        summary: "Waveshaping distortion: clipping, overdrive, harmonics, levelling, rectifying and limiting.",
        params: Distortion.params,
        factoryPresets: [
            // Type, DC block, threshold dB, noise floor dB, parameter 1, parameter 2, repeats.
            distortionPreset("Hard clip -12dB, 80% make-up gain", [0, 0, -12, -70, 0, 80, 0]),
            distortionPreset("Soft clip -12dB, 80% make-up gain", [1, 0, -12, -70, 50, 80, 0]),
            distortionPreset("Fuzz Box", [1, 0, -30, -70, 80, 80, 0]),
            distortionPreset("Walkie-talkie", [1, 0, -50, -70, 60, 80, 0]),
            distortionPreset("Blues drive sustain", [2, 0, -6, -70, 30, 80, 0]),
            distortionPreset("Light Crunch Overdrive", [3, 0, -6, -70, 20, 80, 0]),
            distortionPreset("Heavy Overdrive", [4, 0, -6, -70, 90, 80, 0]),
            distortionPreset("3rd Harmonic (Perfect Fifth)", [5, 0, -6, -70, 100, 60, 0]),
            distortionPreset("Valve Overdrive", [6, 1, -6, -70, 30, 40, 0]),
            distortionPreset("2nd Harmonic (Octave)", [6, 1, -6, -70, 50, 0, 0]),
            distortionPreset("Gated Expansion Distortion", [7, 0, -6, -70, 30, 80, 0]),
            distortionPreset("Leveller, Light, -70dB noise floor", [8, 0, -6, -70, 0, 50, 1]),
            distortionPreset("Leveller, Moderate, -70dB noise floor", [8, 0, -6, -70, 0, 50, 2]),
            distortionPreset("Leveller, Heavy, -70dB noise floor", [8, 0, -6, -70, 0, 50, 3]),
            distortionPreset("Leveller, Heavier, -70dB noise floor", [8, 0, -6, -70, 0, 50, 4]),
            distortionPreset("Leveller, Heaviest, -70dB noise floor", [8, 0, -6, -70, 0, 50, 5]),
            distortionPreset("Half-wave Rectifier", [9, 0, -6, -70, 50, 50, 0]),
            distortionPreset("Full-wave Rectifier", [9, 0, -6, -70, 100, 50, 0]),
            distortionPreset("Full-wave Rectifier (DC blocked)", [9, 1, -6, -70, 100, 50, 0]),
            distortionPreset("Percussion Limiter", [10, 0, -12, -70, 100, 30, 0]),
        ],
        realtime: { Distortion($0) },
        response: { p, _ in Distortion.transferCurve(p) }
    )

    private static let phaser = EffectDescriptor(
        id: "sonique.phaser",
        name: "Phaser",
        category: .distortionModulation,
        summary: "Sweeping notches from swept all-pass stages mixed with the dry signal.",
        params: Phaser.params,
        factoryPresets: [
            EffectPreset("Gentle Swirl", numbers: ["stages": 4, "dryWet": 128, "frequency": 0.3, "depth": 90, "feedback": 20, "outputGain": -6]),
            EffectPreset("Jet Sweep", numbers: ["stages": 12, "dryWet": 160, "frequency": 0.15, "depth": 200, "feedback": 70, "outputGain": -8]),
            EffectPreset("Fast Warble", numbers: ["stages": 6, "dryWet": 128, "frequency": 2.5, "depth": 120, "feedback": -40, "outputGain": -6]),
        ],
        realtime: { Phaser($0) },
        response: { p, _ in Phaser.lfoCurve(p) }
    )

    private static let wahwah = EffectDescriptor(
        id: "sonique.wahwah",
        name: "Wahwah",
        category: .distortionModulation,
        summary: "An auto-wah: a resonant filter swept by an LFO.",
        params: Wahwah.params,
        factoryPresets: [
            EffectPreset("Slow Wah", numbers: ["frequency": 0.5, "depth": 70, "resonance": 2.5, "offset": 30, "outputGain": -6]),
            EffectPreset("Funky Quack", numbers: ["frequency": 3, "depth": 80, "resonance": 5, "offset": 20, "outputGain": -8]),
        ],
        realtime: { Wahwah($0) },
        response: { Wahwah.sweepCurve($0, sampleRate: $1) }
    )

    private static let tremolo = EffectDescriptor(
        id: "sonique.tremolo",
        name: "Tremolo",
        category: .distortionModulation,
        summary: "Rhythmic volume modulation with selectable waveform.",
        params: Tremolo.params,
        factoryPresets: [
            EffectPreset("Classic Amp", numbers: ["waveform": 0, "wet": 50, "frequency": 5]),
            EffectPreset("Helicopter", numbers: ["waveform": 4, "wet": 100, "frequency": 12]),
            EffectPreset("Slow Pulse", numbers: ["waveform": 1, "wet": 60, "frequency": 1]),
        ],
        realtime: { Tremolo($0) },
        response: { p, _ in Tremolo.shapeCurve(p) }
    )

    private static let vocoder = EffectDescriptor(
        id: "sonique.vocoder",
        name: "Vocoder",
        category: .distortionModulation,
        summary: "Imposes the left channel's voice onto the right channel's carrier (robot voice).",
        params: [
            ParamSpec("distance", "Distance", .number(min: 1, max: 120, default: 20), help: "Envelope smoothing: band frequency ÷ distance is the envelope cutoff."),
            ParamSpec("output", "Output choice", .choice(options: ["Both Channels", "Right Only"], default: 0)),
            ParamSpec("bands", "Number of vocoder bands", .integer(min: 10, max: 240, default: 40)),
            ParamSpec("carrierLevel", "Amplitude of carrier wave", .number(min: 0, max: 100, default: 100, unit: .percent),
                      help: "Level of the original audio (right channel) used as carrier."),
            ParamSpec("noiseLevel", "Amplitude of white noise", .number(min: 0, max: 100, default: 0, unit: .percent)),
            ParamSpec("radarLevel", "Amplitude of Radar Needles", .number(min: 0, max: 100, default: 0, unit: .percent)),
            ParamSpec("radarFrequency", "Frequency of Radar Needles", .number(min: 1, max: 100, default: 30, unit: .hertz)),
        ],
        factoryPresets: [
            EffectPreset("Robot (noise carrier)", numbers: ["carrierLevel": 0, "noiseLevel": 70, "radarLevel": 40, "radarFrequency": 60, "bands": 40]),
            EffectPreset("Fine Resolution", numbers: ["bands": 120, "distance": 30]),
        ],
        offline: { Vocoder($0) }
    )

    private static let chorus = EffectDescriptor(
        id: "sonique.chorus",
        name: "Chorus",
        category: .distortionModulation,
        summary: "Thickens the sound with several slowly detuned copies.",
        params: Chorus.params,
        factoryPresets: [
            EffectPreset("Subtle Doubler", numbers: ["voices": 2, "rate": 0.4, "depth": 2, "delay": 15, "mix": 35, "feedback": 0]),
            EffectPreset("Lush Ensemble", numbers: ["voices": 5, "rate": 0.9, "depth": 5, "delay": 25, "mix": 55, "feedback": 10]),
        ],
        realtime: { Chorus($0) }
    )

    private static let flanger = EffectDescriptor(
        id: "sonique.flanger",
        name: "Flanger",
        category: .distortionModulation,
        summary: "A short swept delay with feedback for the classic jet sweep.",
        params: Flanger.params,
        factoryPresets: [
            EffectPreset("Jet Plane", numbers: ["delay": 1, "depth": 4, "rate": 0.15, "feedback": 75, "mix": 50]),
            EffectPreset("Metallic", numbers: ["delay": 0.5, "depth": 1, "rate": 0.5, "feedback": -85, "mix": 50]),
        ],
        realtime: { Flanger($0) },
        response: { p, _ in Flanger.sweepCurve(p) }
    )
}
