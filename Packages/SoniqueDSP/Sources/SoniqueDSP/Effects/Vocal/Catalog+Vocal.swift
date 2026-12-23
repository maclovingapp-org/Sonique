import Foundation

extension EffectRegistry {
    /// Vocal Reduction and Isolation, Noise Suppression (voice).
    static let creativeVocal: [EffectDescriptor] = [vocalReduction, noiseSuppression]

    private static let vocalReduction = EffectDescriptor(
        id: "sonique.vocalReductionIsolation",
        name: "Vocal Reduction and Isolation",
        category: .vocal,
        summary: "Removes or isolates center-panned audio such as lead vocals (stereo tracks).",
        params: [
            ParamSpec("action", "Action", .choice(options: VocalReduction.Action.names, default: 1)),
            ParamSpec("strength", "Strength", .number(min: 0, max: 50, default: 1, unit: .factor, scale: .logarithmic, step: 0.01),
                      help: "1 = V-shaped centre notch; higher removes more partially-centred audio; 0 = off."),
            ParamSpec("lowCut", "Low Cut for Vocals", .number(min: 1, max: 24_000, default: 120, unit: .hertz, scale: .logarithmic)),
            ParamSpec("highCut", "High Cut for Vocals", .number(min: 1, max: 24_000, default: 9_000, unit: .hertz, scale: .logarithmic)),
        ],
        factoryPresets: [
            EffectPreset("Karaoke (keep bass)", numbers: ["action": 1, "strength": 1.5, "lowCut": 150, "highCut": 8_000]),
            EffectPreset("Female Vocal", numbers: ["action": 1, "strength": 1, "lowCut": 170, "highCut": 9_000]),
            EffectPreset("Acapella", numbers: ["action": 2, "strength": 2, "lowCut": 120, "highCut": 9_000]),
        ],
        response: { p, sr in
            let strength = max(p.number("strength", 1), 0.001)
            let points = stride(from: -1.0, through: 1.0, by: 0.02).map { pan -> CurvePoint in
                // Channel similarity of a source panned with constant power at `pan`.
                let angle = (pan + 1) * Double.pi / 4
                let l = cos(angle), r = sin(angle)
                let c = 2 * l * r / (l * l + r * r)
                return CurvePoint(x: pan, y: 1 - pow(c, 1 / strength))
            }
            return ResponseCurve(kind: .shape, points: points, xRange: -1...1, yRange: 0...1, xLabel: "Pan position", yLabel: "Kept (remove actions)")
        },
        offline: { VocalReduction($0) }
    )

    private static let noiseSuppression = EffectDescriptor(
        id: "sonique.noiseSuppression",
        name: "Noise Suppression (voice)",
        category: .vocal,
        summary: "Reduces steady background noise under speech without a noise profile (statistical MCRA + log-MMSE filter).",
        params: [
            ParamSpec("reduction", "Suppression amount", .number(min: 0, max: 40, default: 18, unit: .decibels)),
            ParamSpec("voiceEmphasis", "Voice band emphasis", .number(min: 0, max: 100, default: 50, unit: .percent),
                      help: "Extra suppression below ~100 Hz and above ~7 kHz."),
        ],
        factoryPresets: [
            EffectPreset("Gentle", numbers: ["reduction": 10, "voiceEmphasis": 20]),
            EffectPreset("Podcast", numbers: ["reduction": 18, "voiceEmphasis": 50]),
            EffectPreset("Strong", numbers: ["reduction": 30, "voiceEmphasis": 80]),
        ],
        offline: { NoiseSuppression(reductionDB: $0.number("reduction", 18), voiceEmphasis: $0.number("voiceEmphasis", 50) / 100) }
    )
}
