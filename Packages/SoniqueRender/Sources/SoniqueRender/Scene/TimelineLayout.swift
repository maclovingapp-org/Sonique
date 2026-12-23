import CoreGraphics
import Foundation
import SoniqueCore

/// Geometry shared by the Metal content layer and the UI overlays, so clip titles, envelope
/// points and rulers line up exactly with what is drawn. All rects are in view points (y down,
/// vertical scroll applied).
public enum TimelineLayout {
    /// Vertical inset of clip bodies inside their lane.
    public static let clipInset: CGFloat = 1
    /// Corner radius of clip bodies.
    public static let clipCornerRadius: CGFloat = 4

    /// Regions of one clip.
    public struct ClipAreas: Sendable, Hashable {
        /// Rounded body (4-pt corners).
        public var body: CGRect
        /// Translucent header band at the top of the body.
        public var header: CGRect
        /// Waveform area (nil in spectrogram-only view).
        public var waveform: CGRect?
        /// Spectrogram area (nil in waveform-only view).
        public var spectrogram: CGRect?
    }

    /// Timeline start/end of what a clip draws (includes a live recording tail).
    public static func timeSpan(of clip: TimelineClip, projectRate: Double) -> ClosedRange<Double> {
        let src = ClipSource(clip: clip, projectRate: projectRate)
        return src.timelineStart...max(src.timelineStart, src.timelineEnd)
    }

    /// Screen y of a lane's top.
    public static func laneTop(_ lane: TimelineLane, in scene: TimelineScene) -> CGFloat { lane.y - scene.verticalOffset }

    /// Areas of a clip in a lane.
    public static func areas(of clip: TimelineClip, in lane: TimelineLane, scene: TimelineScene) -> ClipAreas {
        let span = timeSpan(of: clip, projectRate: scene.projectRate)
        let x0 = CGFloat(scene.x(for: span.lowerBound)), x1 = CGFloat(scene.x(for: span.upperBound))
        return areas(x0: x0, x1: x1, laneTop: laneTop(lane, in: scene), lane: lane, headerHeight: clip.headerHeight)
    }

    static func areas(x0: CGFloat, x1: CGFloat, laneTop: CGFloat, lane: TimelineLane, headerHeight: CGFloat) -> ClipAreas {
        let bodyH = max(0, lane.height - 2 * clipInset)
        let body = CGRect(x: x0, y: laneTop + clipInset, width: max(0, x1 - x0), height: bodyH)
        let hh = min(max(headerHeight, 0), bodyH)
        let header = CGRect(x: body.minX, y: body.minY, width: body.width, height: hh)
        let content = CGRect(x: body.minX, y: body.minY + hh, width: body.width, height: bodyH - hh)
        switch lane.view.mode {
        case .waveform:
            return ClipAreas(body: body, header: header, waveform: content, spectrogram: nil)
        case .spectrogram:
            return ClipAreas(body: body, header: header, waveform: nil, spectrogram: content)
        case .multiview:
            let split = CGFloat(min(max(lane.view.multiviewSplit, 0.1), 0.9))
            let wh = (content.height * split).rounded()
            let wave = CGRect(x: content.minX, y: content.minY, width: content.width, height: wh)
            let spec = CGRect(x: content.minX, y: content.minY + wh, width: content.width, height: content.height - wh)
            return ClipAreas(body: body, header: header, waveform: wave, spectrogram: spec)
        }
    }

    /// Rect of channel `index` of `count` inside an area.
    public static func channelRect(_ index: Int, of count: Int, in area: CGRect) -> CGRect {
        let n = max(count, 1)
        let h = area.height / CGFloat(n)
        return CGRect(x: area.minX, y: area.minY + CGFloat(index) * h, width: area.width, height: h)
    }
}
