import Foundation

extension EffectRegistry {
    /// Tone, Noise, Chirp, DTMF, Rhythm Track, Pluck, Risset Drum, Sweep, Impulse, …
    static let generators: [EffectDescriptor] = [
        MeasureKit.chirpDescriptor,
        MeasureKit.dtmfDescriptor,
        MeasureKit.noiseDescriptor,
        MeasureKit.silenceDescriptor,
        MeasureKit.toneDescriptor,
        MeasureKit.pluckDescriptor,
        MeasureKit.rhythmTrackDescriptor,
        MeasureKit.rissetDrumDescriptor,
        MeasureKit.sampleDataImportDescriptor,
        MeasureKit.sweepDescriptor,
        MeasureKit.impulseDescriptor,
        MeasureKit.metronomeTrackDescriptor,
    ]
}
