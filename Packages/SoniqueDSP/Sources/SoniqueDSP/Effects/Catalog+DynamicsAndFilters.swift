import Foundation

extension EffectRegistry {
    /// Volume & compression, fading, EQ & filters, noise removal & repair.
    static let dynamicsAndFilters: [EffectDescriptor] = [
        // Volume and compression
        AmplifyProcessor.descriptor,
        AutoDuckProcessor.descriptor,
        CompressorProcessor.descriptor,
        LimiterProcessor.descriptor,
        LoudnessNormalizationProcessor.descriptor,
        NormalizeProcessor.descriptor,
        LegacyCompressorProcessor.descriptor,
        LegacyLimiterProcessor.descriptor,
        // Fading
        FadeProcessor.descriptor(fadeIn: true),
        FadeProcessor.descriptor(fadeIn: false),
        StudioFadeOutProcessor.descriptor,
        AdjustableFadeProcessor.descriptor,
        CrossfadeProcessor.descriptor,
        // EQ and filters
        BassTrebleProcessor.descriptor,
        FilterCurveEQProcessor.descriptor,
        GraphicEQProcessor.descriptor,
        PassFilterProcessor.descriptor(highPass: true),
        PassFilterProcessor.descriptor(highPass: false),
        NotchFilterProcessor.descriptor,
        ShelfFilterProcessor.descriptor,
        ClassicFilterProcessor.descriptor,
        // Noise removal and repair
        NoiseReductionProcessor.descriptor,
        NoiseGateProcessor.descriptor,
        ClickRemovalProcessor.descriptor,
        ClipFixProcessor.descriptor,
        RepairProcessor.descriptor,
        DeHumProcessor.descriptor,
        DeEsserProcessor.descriptor,
    ]
}
