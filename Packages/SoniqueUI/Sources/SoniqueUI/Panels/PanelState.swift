import SoniqueCore
import SoniqueDSP
import SwiftUI

/// What panels remember while they are behind another tab or closed (P-43): kept on the document, not in
/// the panel views, which are rebuilt when their tab comes to the front.
@MainActor
@Observable
public final class PanelState {
    // Inspector
    public var clipAdvancedOpen = false
    public var projectAdvancedOpen = false
    // Markers
    public var markerSearch = ""
    // History
    public var showStepSizes = false
    // Loudness: the last whole-project measurement, and whether one is running.
    public var projectLoudness: ProjectLoudness?
    public var isMeasuringLoudness = false
    // Contrast
    public var contrastForeground: TimeRange?
    public var contrastBackground: TimeRange?
    // Spectrum
    public var spectrumSize = 2048
    public var spectrumWindow = WindowFunction.hann
    public var spectrumAlgorithm = MeasureKit.SpectrumAlgorithm.spectrum
    public var spectrumLogFrequency = true
    // Macros
    public var selectedMacroID: UUID?

    public init() {}
}

/// Loudness ▸ Measure Whole Project: the mix as it exports (volume, pan, effects, mute and solo).
public struct ProjectLoudness: Equatable, Sendable {
    public var integrated: Double
    public var range: Double
    public var truePeak: Double
    /// The project it measured (its hash in this session); any edit since makes it out of date.
    public var projectHash: Int

    public init(integrated: Double, range: Double, truePeak: Double, projectHash: Int) {
        self.integrated = integrated
        self.range = range
        self.truePeak = truePeak
        self.projectHash = projectHash
    }
}
