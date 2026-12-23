import Foundation

extension EffectRegistry {
    /// Pitch & tempo, delay & reverb, distortion & modulation, special, spectral, vocal.
    static let creative: [EffectDescriptor] =
        creativePitchTempo + creativeDelayReverb + creativeModulation + creativeSpecial + creativeSpectral + creativeVocal
}
