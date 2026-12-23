import Foundation
import SoniqueCore

/// Instantaneous level readout for a meter (linear amplitudes, 0…1+).
public struct MeterLevels: Sendable, Equatable {
    public var peak: [Float]
    public var rms: [Float]
    public var hold: [Float]
    public var clipped: Bool

    public init(peak: [Float] = [], rms: [Float] = [], hold: [Float] = [], clipped: Bool = false) {
        self.peak = peak
        self.rms = rms
        self.hold = hold
        self.clipped = clipped
    }

    public static let silent = MeterLevels()
}

/// Supplies live levels to meters. Implemented by the audio engine integration; meters
/// poll it from a `TimelineView(.animation)` only while audio is running.
@MainActor
public protocol MeterSource: AnyObject {
    var isActive: Bool { get }
    func levels(track: TrackID) -> MeterLevels
    func inputLevels(track: TrackID) -> MeterLevels
    var playbackLevels: MeterLevels { get }
    var recordingLevels: MeterLevels { get }
    func resetClip(track: TrackID?)
}
