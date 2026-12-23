import Foundation

/// De-hum: a cascade of notch filters at the mains frequency (50 or 60 Hz) and its
/// harmonics, built on the Notch Filter design.
public final class DeHumProcessor: DynamicsKit.SectionFilterProcessor, @unchecked Sendable {
    static let maximumHarmonics = 20

    public init(parameters: EffectParameters) {
        super.init(parameters: parameters, specs: DeHumProcessor.specs, maxSections: DeHumProcessor.maximumHarmonics, design: DeHumProcessor.design)
    }

    static let specs: [ParamSpec] = [
        ParamSpec("mains", "Mains frequency", .choice(options: ["50 Hz", "60 Hz"], default: 1)),
        ParamSpec("harmonics", "Harmonics", .integer(min: 1, max: maximumHarmonics, default: 8),
                  help: "Number of notches: the fundamental plus its multiples."),
        ParamSpec("q", "Notch Q", .number(min: 1, max: 200, default: 30, scale: .logarithmic),
                  help: "Higher values make narrower notches that leave nearby frequencies untouched."),
        ParamSpec("fineTune", "Fine tune", .number(min: -2, max: 2, default: 0, unit: .hertz, step: 0.01), advanced: true),
    ]

    @Sendable static func design(_ p: EffectParameters, _ sampleRate: Double) -> DynamicsKit.SectionDesign {
        let f0 = (p.int("mains", 1) == 0 ? 50.0 : 60.0) + p.number("fineTune")
        let q = max(p.number("q", 30), 1)
        var sections: [BiquadCoefficients] = []
        for k in 1...max(p.int("harmonics", 8), 1) {
            let f = f0 * Double(k)
            guard f < sampleRate * 0.45 else { break }
            // Constant bandwidth in Hz across harmonics: Q scales with the harmonic number.
            sections.append(.design(.notch, frequency: f, sampleRate: sampleRate, q: q * Double(k)))
        }
        return DynamicsKit.SectionDesign(sections: sections)
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.deHum",
        name: "De-hum",
        category: .noiseRepair,
        summary: "Removes mains hum and its harmonics with a bank of narrow notch filters.",
        params: specs,
        factoryPresets: [
            EffectPreset("50 Hz (Europe, Asia)", numbers: ["mains": 0, "harmonics": 8, "q": 30]),
            EffectPreset("60 Hz (Americas)", numbers: ["mains": 1, "harmonics": 8, "q": 30]),
            EffectPreset("50 Hz Heavy Buzz", numbers: ["mains": 0, "harmonics": 20, "q": 20]),
            EffectPreset("60 Hz Heavy Buzz", numbers: ["mains": 1, "harmonics": 20, "q": 20]),
        ],
        realtime: { DeHumProcessor(parameters: $0) },
        response: { p, sr in
            let d = design(p.normalized(for: specs), sr)
            return DynamicsKit.frequencyResponse(sampleRate: sr, yRange: -60...6) { d.magnitudeDB(at: $0, sampleRate: sr) }
        },
        offline: { DynamicsKit.RealtimeRenderer(DeHumProcessor(parameters: $0)) }
    )
}
