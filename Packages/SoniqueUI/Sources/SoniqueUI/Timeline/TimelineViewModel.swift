import Foundation
import Observation
import SoniqueCore

/// Editing tools. Drawing always requires explicitly choosing Draw.
public enum EditTool: String, CaseIterable, Codable, Sendable, Identifiable {
    case selection, split, zoom, trim, draw

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .selection: "Select"
        case .split: "Split"
        case .zoom: "Zoom"
        case .trim: "Trim"
        case .draw: "Draw"
        }
    }

    public var systemImage: String {
        switch self {
        case .selection: "cursorarrow"
        case .split: "scissors"
        case .zoom: "magnifyingglass"
        case .trim: "arrow.left.and.right.square"
        case .draw: "pencil.tip"
        }
    }

    public var instruction: String {
        switch self {
        case .selection: "Clips moves whole clips. Range selects audio within a clip."
        case .split: "Click to cut a clip in two. Esc returns to selecting."
        case .zoom: "Click to zoom in, ⇧-click to zoom out. Esc returns to selecting."
        case .trim: "Drag over what to keep; the rest of the clip is removed. Esc returns to selecting."
        case .draw: "Repair single samples when zoomed all the way in. Esc returns to selecting."
        }
    }
}

/// Live, non-undoable view state of one document's timeline: zoom, scroll, tool, hover.
/// Kept apart from `Project` so 60 fps scrolling never invalidates model observers.
@MainActor
@Observable
public final class TimelineViewModel {
    /// Horizontal zoom in points per second.
    public var pointsPerSecond: Double = 100
    /// Timeline time at the left edge of the lanes.
    public var scrollTime: Double = 0
    /// Where dragged files would land on an existing track (drawn as a ghost clip).
    public var dropPreview: DropPreview?
    /// The clip under the pointer (its fade handles are drawn and live).
    public var hoverClipID: ClipID?
    /// The project's length, for limiting horizontal scrolling (T-48).
    public var contentDuration: Double = 0
    /// Vertical scroll offset of the track stack, points.
    public var verticalScroll: Double = 0
    /// Width of the lane area, points (set by the canvas).
    public var visibleWidth: Double = 800
    public var visibleHeight: Double = 400
    public var tool: EditTool = .selection
    /// Two visible editing modes: move whole clips, or select a range of audio.
    public var moveClipsByDefault = true
    public var timeFormat: TimeFormat = .hhmmssMilliseconds
    public var snap: SnapMode = .off
    /// Header column width the user chose (200 to 320; dragged on the divider).
    public var headerWidth: Double = 300
    /// Extra-small windows draw the headers at most 200 wide.
    public var compactHeaders = false
    /// Height of each lane as laid out (auto heights included), for the header column.
    public var laneHeights: [TrackID: Double] = [:]
    /// Height of the whole track document (tracks, add row, spare grid) and of what is visible.
    public var contentHeight: Double = 0
    /// Time under the mouse (for the ruler hairline), nil when outside.
    public var hoverTime: Double?
    /// Stored cursor (Select ▸ Store Cursor).
    public var storedCursor: Double?
    public var storedSelection: Selection?
    /// Spectral bounds remembered by Toggle Spectral Selection.
    public var storedSpectral: (Double?, Double?)?
    /// Zoom toggle presets (View ▸ Zoom Toggle).
    public var zoomPresetA: Double = 100
    public var zoomPresetB: Double = 1000
    public var showEnvelopes = false
    /// Increments to request the canvas to redraw even without model changes.
    public var redrawToken = 0

    public static let minPointsPerSecond = 0.01
    public static let maxPointsPerSecond = 400_000.0

    public init() {}

    public var effectiveTool: EditTool { tool }

    /// The width the header column is drawn at.
    public var headerColumnWidth: Double { compactHeaders ? min(headerWidth, 220) : headerWidth }
    public static let headerWidthRange: ClosedRange<Double> = 200...420

    public var visibleDuration: Double { visibleWidth / pointsPerSecond }
    public var visibleRange: TimeRange { TimeRange(scrollTime, scrollTime + visibleDuration) }

    @inline(__always) public func x(for time: Double) -> Double { (time - scrollTime) * pointsPerSecond }
    @inline(__always) public func time(forX x: Double) -> Double { scrollTime + x / pointsPerSecond }

    /// Zooms by `factor` keeping the time under `anchorX` fixed.
    public func zoom(by factor: Double, anchorX: Double? = nil) {
        let ax = anchorX ?? visibleWidth / 2
        let anchorTime = time(forX: ax)
        pointsPerSecond = (pointsPerSecond * factor).clamped(TimelineViewModel.minPointsPerSecond, TimelineViewModel.maxPointsPerSecond)
        scrollTime = max(0, anchorTime - ax / pointsPerSecond)
    }

    /// Shows `range` filling the visible width (with a small margin).
    public func zoom(to range: TimeRange, margin: Double = 0.03) {
        guard range.duration > 0 else { return }
        let pps = visibleWidth / (range.duration * (1 + 2 * margin))
        pointsPerSecond = pps.clamped(TimelineViewModel.minPointsPerSecond, TimelineViewModel.maxPointsPerSecond)
        scrollTime = max(0, range.start - range.duration * margin)
    }

    /// Scrolls so `t` is visible; `page` jumps a page, otherwise centres.
    public func reveal(_ t: Double, page: Bool) {
        let r = visibleRange
        if t >= r.start && t <= r.end { return }
        scrollTime = max(0, page ? t - visibleDuration * 0.05 : t - visibleDuration / 2)
    }

    /// Scrolls, never further right than half a screen past the end of the project (T-48).
    public func scroll(byPoints dx: Double) {
        let limit = max(0, contentDuration - visibleDuration / 2)
        scrollTime = min(max(0, scrollTime + dx / pointsPerSecond), max(limit, scrollTime))
    }

    /// Samples per point at the current zoom (Draw tool engages below ~1/3).
    public func samplesPerPoint(sampleRate: Double) -> Double { sampleRate / pointsPerSecond }
}

extension Comparable {
    @inline(__always) func clamped(_ lo: Self, _ hi: Self) -> Self { min(max(self, lo), hi) }
}

/// A file drop's landing place on an existing track.
public struct DropPreview: Equatable, Sendable {
    public var trackID: TrackID?
    public var time: Double
}
