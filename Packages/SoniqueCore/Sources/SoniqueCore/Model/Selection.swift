import Foundation

/// The editing selection: a time range across a set of tracks, plus optional
/// spectral bounds and explicitly selected clips/labels.
public struct Selection: Hashable, Codable, Sendable {
    public var start: Double
    public var end: Double
    public var trackIDs: Set<TrackID>
    public var clipIDs: Set<ClipID>
    public var labelIDs: Set<LabelID>
    /// Spectral selection bounds in Hz (both nil when none).
    public var lowHz: Double?
    public var highHz: Double?

    public init(start: Double = 0, end: Double = 0, trackIDs: Set<TrackID> = [], clipIDs: Set<ClipID> = [], labelIDs: Set<LabelID> = []) {
        self.start = min(start, end)
        self.end = max(start, end)
        self.trackIDs = trackIDs
        self.clipIDs = clipIDs
        self.labelIDs = labelIDs
    }

    public var duration: Double { end - start }
    /// A zero-length selection is an insertion cursor.
    public var isCursor: Bool { end - start < 1e-9 }
    public var range: TimeRange { TimeRange(start, end) }
    public var hasSpectral: Bool { lowHz != nil && highHz != nil }
    public var spectralRange: ClosedRange<Double>? {
        guard let l = lowHz, let h = highHz, h > l else { return nil }
        return l...h
    }

    /// Centre frequency (geometric mean) for the spectral selection.
    public var centerHz: Double? {
        guard let r = spectralRange else { return nil }
        return sqrt(max(r.lowerBound, 1) * r.upperBound)
    }

    public mutating func setRange(_ a: Double, _ b: Double) {
        start = max(0, min(a, b))
        end = max(0, max(a, b))
    }

    public mutating func setCursor(_ t: Double) {
        start = max(0, t)
        end = max(0, t)
    }

    public mutating func clearSpectral() {
        lowHz = nil
        highHz = nil
    }
}
