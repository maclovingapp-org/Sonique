import Foundation

/// High-Pass and Low-Pass Filter (Audacity's `highpass.ny` / `lowpass.ny`): Butterworth
/// filters with 6, 12, 24, 36 or 48 dB/octave roll-off.
public final class PassFilterProcessor: DynamicsKit.SectionFilterProcessor, @unchecked Sendable {
    /// Roll-off choices and the Butterworth order each one maps to.
    public static let rolloffOptions = ["6 dB", "12 dB", "24 dB", "36 dB", "48 dB"]
    static let orders = [1, 2, 4, 6, 8]

    public let isHighPass: Bool

    public init(highPass: Bool, parameters: EffectParameters) {
        isHighPass = highPass
        super.init(parameters: parameters, specs: PassFilterProcessor.specs, maxSections: 4) { p, sr in
            PassFilterProcessor.design(highPass: highPass, p, sampleRate: sr)
        }
    }

    static let specs: [ParamSpec] = [
        ParamSpec("frequency", "Frequency", .number(min: 1, max: 96_000, default: 1000, unit: .hertz, scale: .logarithmic),
                  help: "Cutoff frequency (−3 dB point)."),
        ParamSpec("rolloff", "Roll-off", .choice(options: rolloffOptions, default: 0),
                  help: "Steepness in dB per octave."),
    ]

    /// The Butterworth cascade for the given parameters.
    public static func design(highPass: Bool, _ p: EffectParameters, sampleRate: Double) -> DynamicsKit.SectionDesign {
        let order = orders[min(max(p.int("rolloff"), 0), orders.count - 1)]
        let f = min(max(p.number("frequency", 1000), 1), sampleRate * 0.499)
        return DynamicsKit.SectionDesign(sections: BiquadCascade.butterworth(highPass: highPass, order: order, frequency: f, sampleRate: sampleRate))
    }

    static func descriptor(highPass: Bool) -> EffectDescriptor {
        EffectDescriptor(
            id: highPass ? "sonique.highPassFilter" : "sonique.lowPassFilter",
            name: highPass ? "High-Pass Filter" : "Low-Pass Filter",
            category: .eqFilters,
            summary: highPass ? "Passes frequencies above the cutoff and attenuates those below it."
                : "Passes frequencies below the cutoff and attenuates those above it.",
            params: specs,
            factoryPresets: highPass
                ? [EffectPreset("Rumble Filter (80 Hz)", numbers: ["frequency": 80, "rolloff": 2]),
                   EffectPreset("Speech Clean-up (100 Hz)", numbers: ["frequency": 100, "rolloff": 1]),
                   EffectPreset("DC and Subsonic (20 Hz)", numbers: ["frequency": 20, "rolloff": 1])]
                : [EffectPreset("Hiss Filter (8 kHz)", numbers: ["frequency": 8000, "rolloff": 2]),
                   EffectPreset("Telephone Top (3.4 kHz)", numbers: ["frequency": 3400, "rolloff": 3]),
                   EffectPreset("Subwoofer (120 Hz)", numbers: ["frequency": 120, "rolloff": 4])],
            realtime: { PassFilterProcessor(highPass: highPass, parameters: $0) },
            response: { p, sr in
                let d = design(highPass: highPass, p.normalized(for: specs), sampleRate: sr)
                return DynamicsKit.frequencyResponse(sampleRate: sr, yRange: -60...6) { d.magnitudeDB(at: $0, sampleRate: sr) }
            },
            offline: { DynamicsKit.RealtimeRenderer(PassFilterProcessor(highPass: highPass, parameters: $0)) }
        )
    }
}

/// Notch Filter (Audacity's `notch.ny`): removes a narrow band around a frequency.
public final class NotchFilterProcessor: DynamicsKit.SectionFilterProcessor, @unchecked Sendable {
    public init(parameters: EffectParameters) {
        super.init(parameters: parameters, specs: NotchFilterProcessor.specs, maxSections: 1, design: NotchFilterProcessor.design)
    }

    static let specs: [ParamSpec] = [
        ParamSpec("frequency", "Frequency", .number(min: 1, max: 96_000, default: 60, unit: .hertz, scale: .logarithmic),
                  help: "Centre of the notch."),
        ParamSpec("q", "Q (higher value reduces width)", .number(min: 0.1, max: 1000, default: 1, scale: .logarithmic),
                  help: "Quality factor: higher values make a narrower notch."),
    ]

    @Sendable static func design(_ p: EffectParameters, _ sampleRate: Double) -> DynamicsKit.SectionDesign {
        let f = min(max(p.number("frequency", 60), 1), sampleRate * 0.499)
        return DynamicsKit.SectionDesign(sections: [.design(.notch, frequency: f, sampleRate: sampleRate, q: max(p.number("q", 1), 0.1))])
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.notchFilter",
        name: "Notch Filter",
        category: .eqFilters,
        summary: "Greatly attenuates a narrow frequency band, such as mains hum or a whistle.",
        params: specs,
        factoryPresets: [
            EffectPreset("50 Hz Hum", numbers: ["frequency": 50, "q": 10]),
            EffectPreset("60 Hz Hum", numbers: ["frequency": 60, "q": 10]),
            EffectPreset("Wide 1 kHz", numbers: ["frequency": 1000, "q": 1]),
        ],
        realtime: { NotchFilterProcessor(parameters: $0) },
        response: { p, sr in
            let d = design(p.normalized(for: specs), sr)
            return DynamicsKit.frequencyResponse(sampleRate: sr, yRange: -60...6) { d.magnitudeDB(at: $0, sampleRate: sr) }
        },
        offline: { DynamicsKit.RealtimeRenderer(NotchFilterProcessor(parameters: $0)) }
    )
}

/// Shelf Filter: a low or high shelving boost/cut (RBJ cookbook shelf with slope S).
public final class ShelfFilterProcessor: DynamicsKit.SectionFilterProcessor, @unchecked Sendable {
    public init(parameters: EffectParameters) {
        super.init(parameters: parameters, specs: ShelfFilterProcessor.specs, maxSections: 1, design: ShelfFilterProcessor.design)
    }

    static let specs: [ParamSpec] = [
        ParamSpec("type", "Type", .choice(options: ["Low shelf", "High shelf"], default: 0)),
        ParamSpec("frequency", "Frequency", .number(min: 10, max: 96_000, default: 1000, unit: .hertz, scale: .logarithmic),
                  help: "Shelf midpoint (half the gain is reached here)."),
        ParamSpec("gain", "Gain", .number(min: -30, max: 30, default: 0, unit: .decibels)),
        ParamSpec("slope", "Slope", .number(min: 0.1, max: 1, default: 1),
                  help: "Shelf slope S; 1 is the steepest slope without overshoot."),
    ]

    @Sendable static func design(_ p: EffectParameters, _ sampleRate: Double) -> DynamicsKit.SectionDesign {
        let shape: BiquadCoefficients.Shape = p.int("type") == 1 ? .highShelf : .lowShelf
        let f = min(max(p.number("frequency", 1000), 1), sampleRate * 0.499)
        return DynamicsKit.SectionDesign(sections: [.design(shape, frequency: f, sampleRate: sampleRate, q: p.number("slope", 1), gainDB: p.number("gain"))])
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.shelfFilter",
        name: "Shelf Filter",
        category: .eqFilters,
        summary: "Boosts or cuts everything below (low shelf) or above (high shelf) a frequency.",
        params: specs,
        factoryPresets: [
            EffectPreset("Warmth (+3 dB below 200 Hz)", numbers: ["type": 0, "frequency": 200, "gain": 3, "slope": 0.7]),
            EffectPreset("Air (+4 dB above 10 kHz)", numbers: ["type": 1, "frequency": 10_000, "gain": 4, "slope": 0.7]),
            EffectPreset("De-mud (−4 dB below 300 Hz)", numbers: ["type": 0, "frequency": 300, "gain": -4, "slope": 1]),
        ],
        realtime: { ShelfFilterProcessor(parameters: $0) },
        response: { p, sr in
            let d = design(p.normalized(for: specs), sr)
            return DynamicsKit.frequencyResponse(sampleRate: sr) { d.magnitudeDB(at: $0, sampleRate: sr) }
        },
        offline: { DynamicsKit.RealtimeRenderer(ShelfFilterProcessor(parameters: $0)) }
    )
}

/// Bass and Treble (Audacity's `BassTreble.cpp`): 250 Hz low shelf and 4 kHz high shelf
/// with slope 0.4, plus an output volume that can be linked to the tone controls.
public final class BassTrebleProcessor: DynamicsKit.SectionFilterProcessor, @unchecked Sendable {
    public init(parameters: EffectParameters) {
        super.init(parameters: parameters, specs: BassTrebleProcessor.specs, maxSections: 2, design: BassTrebleProcessor.design)
    }

    static let specs: [ParamSpec] = [
        ParamSpec("bass", "Bass", .number(min: -30, max: 30, default: 0, unit: .decibels)),
        ParamSpec("treble", "Treble", .number(min: -30, max: 30, default: 0, unit: .decibels)),
        ParamSpec("gain", "Volume", .number(min: -30, max: 30, default: 0, unit: .decibels)),
        ParamSpec("link", "Link Volume control", .toggle(default: false),
                  help: "Automatically lowers the volume as bass or treble are boosted (and raises it on cuts)."),
    ]

    /// Volume offset applied when "Link Volume control" is on (Audacity's UpdateGain rule:
    /// boosts count half, cuts a quarter).
    static func linkedOffset(bass: Double, treble: Double) -> Double {
        func comp(_ x: Double) -> Double { x > 0 ? x / 2 : x / 4 }
        return -(comp(bass) + comp(treble))
    }

    @Sendable static func design(_ p: EffectParameters, _ sampleRate: Double) -> DynamicsKit.SectionDesign {
        let bass = p.number("bass"), treble = p.number("treble")
        var volume = p.number("gain")
        if p.bool("link") { volume = min(max(volume + linkedOffset(bass: bass, treble: treble), -30), 30) }
        var sections: [BiquadCoefficients] = []
        if bass != 0 { sections.append(.design(.lowShelf, frequency: 250, sampleRate: sampleRate, q: 0.4, gainDB: bass)) }
        if treble != 0 { sections.append(.design(.highShelf, frequency: min(4000, sampleRate * 0.45), sampleRate: sampleRate, q: 0.4, gainDB: treble)) }
        return DynamicsKit.SectionDesign(sections: sections, gain: Decibels.toLinear(volume))
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.bassAndTreble",
        name: "Bass and Treble",
        category: .eqFilters,
        summary: "Simple tone control: shelving boost or cut of bass and treble, plus volume.",
        params: specs,
        factoryPresets: [
            EffectPreset("Bass Boost", numbers: ["bass": 6, "treble": 0, "gain": 0, "link": 1]),
            EffectPreset("Treble Boost", numbers: ["bass": 0, "treble": 6, "gain": 0, "link": 1]),
            EffectPreset("Loudness Contour", numbers: ["bass": 6, "treble": 4, "gain": -3, "link": 0]),
            EffectPreset("Thin", numbers: ["bass": -9, "treble": 3, "gain": 0, "link": 0]),
        ],
        realtime: { BassTrebleProcessor(parameters: $0) },
        response: { p, sr in
            let d = design(p.normalized(for: specs), sr)
            return DynamicsKit.frequencyResponse(sampleRate: sr) { d.magnitudeDB(at: $0, sampleRate: sr) }
        },
        offline: { DynamicsKit.RealtimeRenderer(BassTrebleProcessor(parameters: $0)) }
    )
}
