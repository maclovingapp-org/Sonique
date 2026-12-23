import CoreGraphics
import SoniqueCore

/// Vertical layout of the track stack, shared by headers, lanes and the overlay.
///
/// Until the user resizes a track by hand (`ProjectViewState.autoTrackHeights`), expanded tracks grow
/// from their default heights to fill the visible height (audio tracks 96 to 220 pt each), so small
/// projects leave no empty black area under the tracks.
public struct TrackLayout: Equatable {
    public struct Lane: Equatable {
        public let trackID: TrackID
        public let index: Int
        public let y: CGFloat
        public let height: CGFloat
        public var maxY: CGFloat { y + height }
    }

    public static let collapsedHeight: CGFloat = 34
    /// The add-track row under the last track.
    public static let addRowHeight: CGFloat = 40
    public static let bottomPadding: CGFloat = 120
    public static let autoMin: CGFloat = 96
    public static let autoMax: CGFloat = 220

    public let lanes: [Lane]
    public let totalHeight: CGFloat

    /// `fill` is the height to fill with auto heights (nil keeps every track's stored height).
    public init(project: Project, fill: CGFloat? = nil) {
        let heights = TrackLayout.heights(for: project, fill: project.viewState.autoTrackHeights ? fill : nil)
        var y: CGFloat = 0
        var out = [Lane]()
        out.reserveCapacity(project.tracks.count)
        for (i, t) in project.tracks.enumerated() {
            out.append(Lane(trackID: t.id, index: i, y: y, height: heights[i]))
            y += heights[i]
        }
        lanes = out
        totalHeight = y
    }

    public static func height(of t: Track) -> CGFloat {
        t.isCollapsed ? collapsedHeight : CGFloat(max(t.height, 40))
    }

    /// Heights for every track; with `fill`, audio tracks share the spare height (each at most 220).
    public static func heights(for project: Project, fill: CGFloat?) -> [CGFloat] {
        guard let fill else { return project.tracks.map(height(of:)) }
        var h: [CGFloat] = project.tracks.map { t in
            if t.isCollapsed { return collapsedHeight }
            switch t.kind {
            case .audio: return max(t.channelCount >= 2 ? CGFloat(Track.defaultStereoHeight) : CGFloat(Track.defaultHeight), autoMin)
            case .label: return 64
            case .time: return 96
            }
        }
        let growable = project.tracks.indices.filter { project.tracks[$0].kind == .audio && !project.tracks[$0].isCollapsed }
        var spare = fill - addRowHeight - h.reduce(0, +)
        // Share the spare height in proportion to the defaults, a few passes so capped tracks pass theirs on.
        for _ in 0..<4 where spare > 0.5 {
            let open = growable.filter { h[$0] < autoMax }
            guard !open.isEmpty else { break }
            let base = open.reduce(CGFloat(0)) { $0 + h[$1] }
            var used: CGFloat = 0
            for i in open {
                let add = min(spare * h[i] / base, autoMax - h[i])
                h[i] += add
                used += add
            }
            spare -= used
        }
        return h.map { $0.rounded() }
    }

    /// Lane containing document y (nil below the last lane).
    public func lane(atY y: CGFloat) -> Lane? {
        guard y >= 0 else { return lanes.first }
        var lo = 0, hi = lanes.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let l = lanes[mid]
            if y < l.y { hi = mid - 1 } else if y >= l.maxY { lo = mid + 1 } else { return l }
        }
        return nil
    }

    public func lane(for id: TrackID) -> Lane? { lanes.first { $0.trackID == id } }
}
