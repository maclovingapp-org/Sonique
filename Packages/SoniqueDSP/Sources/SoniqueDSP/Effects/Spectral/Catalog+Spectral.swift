import Foundation

extension EffectRegistry {
    /// Spectral Delete, Spectral Edit Multi Tool, Spectral Edit Parametric EQ, Spectral Edit Shelves.
    static let creativeSpectral: [EffectDescriptor] = [spectralDelete, spectralMulti, spectralParametric, spectralShelves]

    private static let spectralGain = ParamSpec("gain", "Gain", .number(min: -24, max: 24, default: 0, unit: .decibels))

    private static let spectralDelete = EffectDescriptor(
        id: "sonique.spectralDelete",
        name: "Spectral Delete",
        category: .spectral,
        summary: "Removes the selected frequency band for the selected time.",
        params: [],
        requiresSpectralSelection: true,
        offline: { _ in SpectralDelete() }
    )

    private static let spectralMulti = EffectDescriptor(
        id: "sonique.spectralEditMulti",
        name: "Spectral Edit Multi Tool",
        category: .spectral,
        summary: "Notch between both bounds; with one bound, removes the selected side (high-pass or low-pass).",
        params: [],
        requiresSpectralSelection: true,
        offline: { _ in SpectralEditFilter(tool: .multiTool) }
    )

    private static let spectralParametric = EffectDescriptor(
        id: "sonique.spectralEditParametricEQ",
        name: "Spectral Edit Parametric EQ",
        category: .spectral,
        summary: "Boosts or cuts the selected band (center and width from the selection).",
        params: [spectralGain],
        factoryPresets: [EffectPreset("Cut −12 dB", numbers: ["gain": -12]), EffectPreset("Boost +6 dB", numbers: ["gain": 6])],
        requiresSpectralSelection: true,
        offline: { SpectralEditFilter(tool: .parametricEQ(gainDB: $0.number("gain"))) }
    )

    private static let spectralShelves = EffectDescriptor(
        id: "sonique.spectralEditShelves",
        name: "Spectral Edit Shelves",
        category: .spectral,
        summary: "Shelving boost or cut defined by the spectral selection's bounds.",
        params: [spectralGain],
        factoryPresets: [EffectPreset("Cut −12 dB", numbers: ["gain": -12]), EffectPreset("Boost +6 dB", numbers: ["gain": 6])],
        requiresSpectralSelection: true,
        offline: { SpectralEditFilter(tool: .shelves(gainDB: $0.number("gain"))) }
    )
}
