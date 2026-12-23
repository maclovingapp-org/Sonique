import CoreGraphics
import Foundation
import SoniqueCore

/// A vertical grid line (beat, bar or second) drawn across every lane.
public struct GridLine: Sendable, Hashable {
    /// Timeline position in seconds.
    public var time: Double
    /// 0…1: how prominent the line is (bars > beats > subdivisions).
    public var emphasis: Float

    public init(time: Double, emphasis: Float) {
        self.time = time
        self.emphasis = emphasis
    }
}

/// One clip as the renderer sees it: the model clip plus presentation state.
public struct TimelineClip: Sendable {
    public var clip: Clip
    /// Height in points of the translucent header band (the UI draws the title on top).
    public var headerHeight: CGFloat
    /// Clip color (straight alpha, sRGB 0…1).
    public var color: SIMD4<Float>
    public var isSelected: Bool
    /// Shows an animated shimmer while a stretch/pitch render is in progress.
    public var isRendering: Bool
    /// Unflushed recording samples appended after the clip's sequences, one array per channel.
    public var liveTail: [[Float]]?

    public init(clip: Clip, headerHeight: CGFloat = 20, color: SIMD4<Float>, isSelected: Bool = false, isRendering: Bool = false, liveTail: [[Float]]? = nil) {
        self.clip = clip
        self.headerHeight = headerHeight
        self.color = color
        self.isSelected = isSelected
        self.isRendering = isRendering
        self.liveTail = liveTail
    }
}

/// One track lane: its vertical placement, view settings and clips.
public struct TimelineLane: Sendable {
    public var id: UUID
    /// Top of the lane in content coordinates (points, y grows downward).
    public var y: CGFloat
    public var height: CGFloat
    public var kind: TrackKind
    public var view: TrackViewSettings
    public var channelCount: Int
    /// Track color (used for the lane accent; clips carry their own color).
    public var color: SIMD4<Float>
    public var isSelected: Bool
    public var clips: [TimelineClip]
    public var isRecording: Bool

    public init(
        id: UUID, y: CGFloat, height: CGFloat, kind: TrackKind = .audio, view: TrackViewSettings = TrackViewSettings(),
        channelCount: Int, color: SIMD4<Float>, isSelected: Bool = false, clips: [TimelineClip] = [], isRecording: Bool = false
    ) {
        self.id = id
        self.y = y
        self.height = height
        self.kind = kind
        self.view = view
        self.channelCount = channelCount
        self.color = color
        self.isSelected = isSelected
        self.clips = clips
        self.isRecording = isRecording
    }
}

/// Everything the timeline content layer draws in one frame. A plain value: build it on the
/// main actor from the project and view state, then assign it to `TimelineMetalView.scene`.
public struct TimelineScene: Sendable {
    public var store: BlockStore?
    public var projectRate: Double
    /// Timeline time at x = 0.
    public var visibleStart: Double
    /// Horizontal zoom: x = (t − visibleStart) × pointsPerSecond.
    public var pointsPerSecond: Double
    /// Vertical scroll: a lane at content y is drawn at y − verticalOffset.
    public var verticalOffset: CGFloat
    public var lanes: [TimelineLane]
    /// Time selection, tinted on the listed lanes.
    public var timeSelection: (start: Double, end: Double, laneIDs: Set<UUID>)?
    /// Spectral selection, drawn over the spectrogram area of selected lanes.
    public var spectralSelection: (lowHz: Double, highHz: Double)?
    public var gridLines: [GridLine]
    public var palette: RenderPalette
    public var isDark: Bool

    public init(
        store: BlockStore? = nil, projectRate: Double = 48_000, visibleStart: Double = 0, pointsPerSecond: Double = 100,
        verticalOffset: CGFloat = 0, lanes: [TimelineLane] = [], timeSelection: (start: Double, end: Double, laneIDs: Set<UUID>)? = nil,
        spectralSelection: (lowHz: Double, highHz: Double)? = nil, gridLines: [GridLine] = [], palette: RenderPalette = .light, isDark: Bool = false
    ) {
        self.store = store
        self.projectRate = projectRate
        self.visibleStart = visibleStart
        self.pointsPerSecond = pointsPerSecond
        self.verticalOffset = verticalOffset
        self.lanes = lanes
        self.timeSelection = timeSelection
        self.spectralSelection = spectralSelection
        self.gridLines = gridLines
        self.palette = palette
        self.isDark = isDark
    }

    /// An empty scene with the palette for the given appearance.
    public static func empty(isDark: Bool = false) -> TimelineScene {
        TimelineScene(palette: isDark ? .dark : .light, isDark: isDark)
    }

    /// x (points) of a timeline time.
    @inline(__always) public func x(for time: Double) -> Double { (time - visibleStart) * pointsPerSecond }

    /// Timeline time at x (points).
    @inline(__always) public func time(forX x: Double) -> Double { visibleStart + x / max(pointsPerSecond, 1e-12) }

    /// Whether any clip is showing the rendering shimmer (drives continuous animation).
    public var hasAnimatedContent: Bool { lanes.contains { $0.clips.contains(where: \.isRendering) } }
}
