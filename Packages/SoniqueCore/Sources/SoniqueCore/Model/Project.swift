import Foundation
import SoniqueDSP

/// Musical meter.
public struct TimeSignature: Hashable, Codable, Sendable {
    public var upper: Int
    public var lower: Int
    public init(_ upper: Int = 4, _ lower: Int = 4) {
        self.upper = upper
        self.lower = lower
    }
}

/// Default sample format for recording and export.
public enum SampleFormat: String, Codable, Sendable, CaseIterable {
    case int16 = "16-bit PCM"
    case int24 = "24-bit PCM"
    case float32 = "32-bit float"
}

/// Tag metadata written to exported files (Metadata Editor).
public struct ProjectMetadata: Hashable, Codable, Sendable {
    public var title = ""
    public var artist = ""
    public var album = ""
    public var albumArtist = ""
    public var trackNumber = ""
    public var year = ""
    public var genre = ""
    public var comments = ""
    public var copyright = ""
    public var composer = ""
    /// PNG or JPEG artwork bytes.
    public var artwork: Data?
    /// Additional free-form tags (name → value), kept in insertion order by key sort.
    public var custom: [String: String] = [:]

    public init() {}

    public var isEmpty: Bool { self == ProjectMetadata() }
}

/// A time range on the timeline, in seconds.
public struct TimeRange: Hashable, Codable, Sendable {
    public var start: Double
    public var end: Double
    public init(_ start: Double, _ end: Double) {
        self.start = min(start, end)
        self.end = max(start, end)
    }

    public var duration: Double { end - start }
    public var isEmpty: Bool { end - start < 1e-12 }
    public func contains(_ t: Double) -> Bool { t >= start && t < end }
    public func overlaps(_ o: TimeRange) -> Bool { start < o.end && o.start < end }
}

/// View state persisted with the project (zoom, scroll, format).
public struct ProjectViewState: Hashable, Codable, Sendable {
    /// Horizontal zoom in points per second.
    public var pointsPerSecond: Double = 100
    /// Timeline time at the left edge of the track area.
    public var scrollTime: Double = 0
    public var verticalScroll: Double = 0
    public var timeFormat: TimeFormat = .hhmmssMilliseconds
    public var snap: SnapMode = .off
    public var cursor: Double = 0
    public var headerWidth: Double = 300
    /// Integrated loudness the Loudness read-outs measure against (LUFS).
    public var loudnessTarget: Double = -16
    /// Track heights fill the timeline until the user resizes a track by hand.
    public var autoTrackHeights: Bool = true
    /// Open panels, their docks and sizes (UX rebuild P-03). Absent in projects saved before 1.2.
    public var panels: SavedPanelLayout?
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case pointsPerSecond, scrollTime, verticalScroll, timeFormat, snap, cursor, headerWidth, loudnessTarget, autoTrackHeights, panels
    }

    /// Missing keys (projects saved by older versions) decode to the defaults.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ProjectViewState()
        pointsPerSecond = (try? c.decodeIfPresent(Double.self, forKey: .pointsPerSecond)) ?? d.pointsPerSecond
        scrollTime = (try? c.decodeIfPresent(Double.self, forKey: .scrollTime)) ?? d.scrollTime
        verticalScroll = (try? c.decodeIfPresent(Double.self, forKey: .verticalScroll)) ?? d.verticalScroll
        timeFormat = (try? c.decodeIfPresent(TimeFormat.self, forKey: .timeFormat)) ?? d.timeFormat
        snap = (try? c.decodeIfPresent(SnapMode.self, forKey: .snap)) ?? d.snap
        cursor = (try? c.decodeIfPresent(Double.self, forKey: .cursor)) ?? d.cursor
        headerWidth = (try? c.decodeIfPresent(Double.self, forKey: .headerWidth)) ?? d.headerWidth
        loudnessTarget = (try? c.decodeIfPresent(Double.self, forKey: .loudnessTarget)) ?? d.loudnessTarget
        autoTrackHeights = (try? c.decodeIfPresent(Bool.self, forKey: .autoTrackHeights)) ?? d.autoTrackHeights
        panels = try? c.decodeIfPresent(SavedPanelLayout.self, forKey: .panels)
    }
}

/// The panel layout as saved in a project: plain names and numbers, so the core does not depend on the
/// UI's panel types. Unknown panel names (from a newer version) are ignored when it is applied.
public struct SavedPanelLayout: Hashable, Codable, Sendable {
    public var visible: [String]
    public var docks: [String: String]
    public var sideSelection: String?
    public var bottomSelection: String?
    public var sideWidth: Double
    public var bottomHeight: Double
    /// x, y, width, height per floating panel.
    public var floating: [String: [Double]]

    public init(visible: [String] = [], docks: [String: String] = [:], sideSelection: String? = nil, bottomSelection: String? = nil,
                sideWidth: Double = 320, bottomHeight: Double = 240, floating: [String: [Double]] = [:]) {
        self.visible = visible
        self.docks = docks
        self.sideSelection = sideSelection
        self.bottomSelection = bottomSelection
        self.sideWidth = sideWidth
        self.bottomHeight = bottomHeight
        self.floating = floating
    }

    private enum CodingKeys: String, CodingKey { case visible, docks, sideSelection, bottomSelection, sideWidth, bottomHeight, floating }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        visible = (try? c.decodeIfPresent([String].self, forKey: .visible)) ?? []
        docks = (try? c.decodeIfPresent([String: String].self, forKey: .docks)) ?? [:]
        sideSelection = try? c.decodeIfPresent(String.self, forKey: .sideSelection)
        bottomSelection = try? c.decodeIfPresent(String.self, forKey: .bottomSelection)
        sideWidth = (try? c.decodeIfPresent(Double.self, forKey: .sideWidth)) ?? 320
        bottomHeight = (try? c.decodeIfPresent(Double.self, forKey: .bottomHeight)) ?? 240
        floating = (try? c.decodeIfPresent([String: [Double]].self, forKey: .floating)) ?? [:]
    }
}

/// The whole editable document.
public struct Project: Hashable, Codable, Sendable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    public var sampleRate: Double
    public var sampleFormat: SampleFormat
    public var tempo: Double
    public var timeSignature: TimeSignature
    public var tracks: [Track]
    public var masterEffects: [EffectInstance]
    public var masterGainDB: Double
    public var masterEffectsBypassed: Bool
    public var metadata: ProjectMetadata
    public var loopRegion: TimeRange?
    public var isLooping: Bool
    public var punchRegion: TimeRange?
    public var viewState: ProjectViewState

    public init(sampleRate: Double = 48_000, tracks: [Track] = []) {
        formatVersion = Project.currentFormatVersion
        self.sampleRate = sampleRate
        sampleFormat = .float32
        tempo = 120
        timeSignature = TimeSignature()
        self.tracks = tracks
        masterEffects = []
        masterGainDB = 0
        masterEffectsBypassed = false
        metadata = ProjectMetadata()
        loopRegion = nil
        isLooping = false
        punchRegion = nil
        viewState = ProjectViewState()
    }

    /// End of the last clip or label.
    public var duration: Double { tracks.map(\.endTime).max() ?? 0 }

    public var audioTracks: [Track] { tracks.filter { $0.kind == .audio } }
    public var timeTrack: Track? { tracks.first { $0.kind == .time } }

    public func track(id: TrackID) -> Track? { tracks.first { $0.id == id } }
    public func trackIndex(id: TrackID) -> Int? { tracks.firstIndex { $0.id == id } }

    /// Locates a clip anywhere in the project.
    public func locate(clip id: ClipID) -> (track: Int, clip: Int)? {
        for (ti, t) in tracks.enumerated() {
            if let ci = t.clipIndex(id: id) { return (ti, ci) }
        }
        return nil
    }

    /// Locates a label anywhere in the project.
    public func locate(label id: LabelID) -> (track: Int, label: Int)? {
        for (ti, t) in tracks.enumerated() {
            if let li = t.labels.firstIndex(where: { $0.id == id }) { return (ti, li) }
        }
        return nil
    }

    /// Every stored block referenced by the current state.
    public var blockIDs: Set<BlockID> { tracks.reduce(into: Set()) { $0.formUnion($1.blockIDs) } }

    /// Whether any track is soloed (solo makes all others silent).
    public var hasSolo: Bool { tracks.contains { $0.isSoloed } }

    /// Seconds per beat at the project tempo.
    public var secondsPerBeat: Double { 60 / tempo * (4 / Double(timeSignature.lower)) }
    public var secondsPerBar: Double { secondsPerBeat * Double(timeSignature.upper) }

    /// Tracks in the same sync-lock group as `id` (including itself).
    public func syncLockedTracks(with id: TrackID) -> [TrackID] {
        guard let t = track(id: id), let g = t.syncLockGroup else { return [id] }
        return tracks.filter { $0.syncLockGroup == g }.map(\.id)
    }
}
