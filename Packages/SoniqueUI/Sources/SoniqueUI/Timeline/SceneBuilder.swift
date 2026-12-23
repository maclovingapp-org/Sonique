import AppKit
import SoniqueCore
import SoniqueRender

/// Builds the Metal content scene from the document state. Called inside
/// `withObservationTracking`, so every property read here triggers a redraw when it changes.
@MainActor
enum SceneBuilder {
    /// Every clip keeps a title strip of at least 14 pt to select, move and rename it by (T-11).
    static func headerHeight(for track: Track, prefs: Preferences) -> CGFloat {
        guard !track.isCollapsed || track.height > 40 else { return 0 }
        guard prefs.interface.showClipHeaders else { return 14 }
        switch track.view.clipStyle {
        case .modern: return 20
        case .minimal, .classic: return 14
        }
    }

    static func palette(for appearance: NSAppearance) -> (RenderPalette, Bool) {
        // Always dark: near-black lanes and solid clips in their track's colour.
        var p: RenderPalette = .noir
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast { p = p.highContrast() }
        return (p, true)
    }

    static func build(model: DocumentModel, layout: TrackLayout, width: Double, height: Double, verticalOffset: CGFloat, appearance: NSAppearance) -> TimelineScene {
        let project = model.project
        let tl = model.timeline
        let sel = model.selection
        let prefs = model.settings.prefs
        let (palette, dark) = palette(for: appearance)
        let visible = TimeRange(tl.scrollTime, tl.scrollTime + width / tl.pointsPerSecond)
        let margin = 40 / tl.pointsPerSecond
        let top = verticalOffset - 40, bottom = verticalOffset + CGFloat(height) + 40
        let live = model.liveRecordingClips()
        var lanes = [TimelineLane]()
        for (t, l) in zip(project.tracks, layout.lanes) where l.maxY >= top && l.y <= bottom {
            let hh = headerHeight(for: t, prefs: prefs)
            var clips = [TimelineClip]()
            if t.kind == .audio {
                for c in t.clips where c.end >= visible.start - margin && c.start <= visible.end + margin {
                    let rendering = c.needsRender(projectRate: project.sampleRate) && !c.hasValidCache(projectRate: project.sampleRate)
                    clips.append(TimelineClip(
                        clip: c, headerHeight: hh,
                        color: SoniquePalette.rgba(SoniquePalette.nsColor(c.color, track: t.color), appearance: appearance),
                        isSelected: sel.clipIDs.contains(c.id), isRendering: rendering))
                }
                if let rec = live.first(where: { $0.trackID == t.id }) {
                    clips.append(TimelineClip(clip: rec.clip, headerHeight: hh, color: palette.recordingTint, isSelected: false, isRendering: false, liveTail: rec.tail))
                }
            }
            lanes.append(TimelineLane(
                id: t.id, y: l.y, height: l.height, kind: t.kind, view: t.view, channelCount: t.channelCount,
                color: SoniquePalette.rgba(SoniquePalette.nsColor(t.color), appearance: appearance),
                isSelected: sel.trackIDs.contains(t.id), clips: clips, isRecording: live.contains { $0.trackID == t.id }))
        }
        let snapping = tl.snap != .off
        let grid = TimelineGrid.ticks(range: visible, pps: tl.pointsPerSecond, format: tl.timeFormat, context: model.timeContext, minLabelSpacing: 90)
            .map { GridLine(time: $0.time, emphasis: $0.level == 0 ? (snapping ? 0.55 : 0.3) : (snapping ? 0.22 : 0.1)) }
        return TimelineScene(
            store: model.store.blocks,
            projectRate: project.sampleRate,
            visibleStart: tl.scrollTime,
            pointsPerSecond: tl.pointsPerSecond,
            verticalOffset: verticalOffset,
            lanes: lanes,
            timeSelection: sel.isCursor ? nil : (sel.start, sel.end, sel.trackIDs),
            spectralSelection: sel.spectralRange.map { ($0.lowerBound, $0.upperBound) },
            gridLines: grid,
            palette: palette,
            isDark: dark)
    }
}

/// A clip being recorded, shown live on the timeline.
public struct LiveRecordingClip {
    public var trackID: TrackID
    public var clip: Clip
    public var tail: [[Float]]?

    public init(trackID: TrackID, clip: Clip, tail: [[Float]]?) {
        self.trackID = trackID
        self.clip = clip
        self.tail = tail
    }
}
