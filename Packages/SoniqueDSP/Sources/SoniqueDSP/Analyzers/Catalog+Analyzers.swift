import Foundation

extension EffectRegistry {
    /// Contrast, Plot Spectrum, Find Clipping, Beat Finder, Label Sounds, …
    static let analyzers: [EffectDescriptor] = [
        MeasureKit.contrastDescriptor,
        MeasureKit.plotSpectrumDescriptor,
        MeasureKit.findClippingDescriptor,
        MeasureKit.measureRMSDescriptor,
        MeasureKit.beatFinderDescriptor,
        MeasureKit.labelSoundsDescriptor,
        MeasureKit.regularIntervalLabelsDescriptor,
        MeasureKit.sampleDataExportDescriptor,
        MeasureKit.silenceFinderDescriptor,
        MeasureKit.soundFinderDescriptor,
        MeasureKit.tunerDescriptor,
        MeasureKit.loudnessReportDescriptor,
        MeasureKit.stereoAnalysisDescriptor,
        MeasureKit.dspBenchmarkDescriptor,
    ]
}
