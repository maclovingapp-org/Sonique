import AppKit
import SoniqueCore
import SoniqueRender

/// What the mouse is over in a lane.
enum LaneHit: Equatable {
    case empty(TrackID)
    case clipHeader(TrackID, ClipID)
    case clipBody(TrackID, ClipID, spectrogram: Bool, channel: Int)
    case trimEdge(TrackID, ClipID, left: Bool)
    case stretchEdge(TrackID, ClipID, left: Bool)
    case fadeHandle(TrackID, ClipID, fadeIn: Bool)
    case envelopePoint(TrackID, ClipID, index: Int)
    case selectionEdge(left: Bool)
    case label(TrackID, LabelID, part: LabelPart)
    case timePoint(TrackID, index: Int)
    case laneResize(TrackID)
    case none

    enum LabelPart: Equatable { case body, leftEdge, rightEdge, text }
}

/// Geometry helpers shared by the interaction view and overlay (document coordinates:
/// x from the lane area's left edge, y from the top of the track stack).
@MainActor
struct LaneGeometry {
    let model: DocumentModel
    let layout: TrackLayout

    var timeline: TimelineViewModel { model.timeline }

    func x(_ t: Double) -> CGFloat { CGFloat(timeline.x(for: t)) }
    func t(_ x: CGFloat) -> Double { timeline.time(forX: Double(x)) }

    func headerHeight(_ track: Track) -> CGFloat { SceneBuilder.headerHeight(for: track, prefs: model.settings.prefs) }

    /// Clip body rect (same insets as the renderer).
    func clipRect(_ c: Clip, lane: TrackLayout.Lane) -> CGRect {
        let x0 = x(c.start), x1 = x(c.end)
        return CGRect(x: x0, y: lane.y + TimelineLayout.clipInset, width: max(1, x1 - x0), height: lane.height - 2 * TimelineLayout.clipInset)
    }

    /// Waveform (and spectrogram) content rects inside a clip body.
    func contentRects(_ track: Track, body: CGRect) -> (waveform: CGRect?, spectrogram: CGRect?) {
        let hh = headerHeight(track)
        let content = CGRect(x: body.minX, y: body.minY + hh, width: body.width, height: max(0, body.height - hh))
        switch track.view.mode {
        case .waveform: return (content, nil)
        case .spectrogram: return (nil, content)
        case .multiview:
            let split = CGFloat(min(max(track.view.multiviewSplit, 0.1), 0.9))
            let wh = (content.height * split).rounded()
            return (CGRect(x: content.minX, y: content.minY, width: content.width, height: wh),
                    CGRect(x: content.minX, y: content.minY + wh, width: content.width, height: content.height - wh))
        }
    }

    /// y of an envelope value (mirrored about the waveform centre, 1.0 at the unzoomed edge).
    func envelopeY(_ value: Double, in rect: CGRect, zoom: Double) -> CGFloat {
        let half = rect.height / 2
        let v = min(max(value / max(zoom, 0.01), 0), 1.2)
        return rect.midY - half * CGFloat(v)
    }

    func envelopeValue(atY y: CGFloat, in rect: CGRect, zoom: Double) -> Double {
        let half = max(rect.height / 2, 1)
        return min(max(Double((rect.midY - y) / half) * zoom, 0), 2)
    }

    /// Time track: y for a speed percentage (log scale between min and max).
    func timeTrackY(_ value: Double, track: Track, lane: TrackLayout.Lane) -> CGFloat {
        let e = track.timeEnvelope
        let lo = log(max(e.minValue, 1)), hi = log(max(e.maxValue, e.minValue + 1))
        let f = (log(max(value, 1)) - lo) / (hi - lo)
        return lane.maxY - 6 - CGFloat(f) * (lane.height - 12)
    }

    func timeTrackValue(atY y: CGFloat, track: Track, lane: TrackLayout.Lane) -> Double {
        let e = track.timeEnvelope
        let lo = log(max(e.minValue, 1)), hi = log(max(e.maxValue, e.minValue + 1))
        let f = Double((lane.maxY - 6 - y) / max(lane.height - 12, 1))
        return exp(lo + min(max(f, 0), 1) * (hi - lo))
    }

    /// Label geometry: flag/region on the lane, text bubble at the top.
    func labelRects(_ l: MarkerLabel, lane: TrackLayout.Lane) -> (region: CGRect, bubble: CGRect) {
        let x0 = x(l.start), x1 = x(l.end)
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let w = max((l.text as NSString).size(withAttributes: [.font: font]).width + 16, 24)
        let bubble = CGRect(x: x0 - (l.isPoint ? w / 2 : 0), y: lane.y + 6, width: l.isPoint ? w : max(w, x1 - x0), height: 20)
        return (CGRect(x: x0, y: lane.y, width: max(x1 - x0, 1), height: lane.height), bubble)
    }

    func hit(at p: CGPoint, envelopeMode: Bool) -> LaneHit {
        guard let lane = layout.lane(atY: p.y), let track = model.project.track(id: lane.trackID) else { return .none }
        // The bottom 8 pt of a lane resizes the track (T-22).
        if p.y > lane.maxY - 8 && p.y <= lane.maxY + 1 && !track.isCollapsed { return .laneResize(track.id) }
        let sel = model.selection
        switch track.kind {
        case .label:
            for l in track.labels.reversed() {
                let r = labelRects(l, lane: lane)
                if r.bubble.contains(p) { return .label(track.id, l.id, part: .text) }
                if !l.isPoint {
                    if abs(p.x - r.region.minX) < 4 { return .label(track.id, l.id, part: .leftEdge) }
                    if abs(p.x - r.region.maxX) < 4 { return .label(track.id, l.id, part: .rightEdge) }
                } else if abs(p.x - r.region.minX) < 4 {
                    return .label(track.id, l.id, part: .body)
                }
            }
            return .empty(track.id)
        case .time:
            for (i, pt) in track.timeEnvelope.points.enumerated() {
                if hypot(x(pt.time) - p.x, timeTrackY(pt.value, track: track, lane: lane) - p.y) < 6 { return .timePoint(track.id, index: i) }
            }
            return .empty(track.id)
        case .audio:
            break
        }
        // Selection edges take priority on selected tracks.
        if sel.clipIDs.isEmpty && !sel.isCursor && sel.trackIDs.contains(track.id) {
            if abs(p.x - x(sel.start)) < 4 { return .selectionEdge(left: true) }
            if abs(p.x - x(sel.end)) < 4 { return .selectionEdge(left: false) }
        }
        for c in track.clips.reversed() {
            let body = clipRect(c, lane: lane)
            guard body.insetBy(dx: -5, dy: 0).contains(p) else { continue }
            let hh = headerHeight(track)
            let (wave, spec) = contentRects(track, body: body)
            // Envelope points.
            if envelopeMode, let wr = wave {
                for (i, pt) in c.envelope.points.enumerated() {
                    let px = x(c.sourceStart + pt.time)
                    if hypot(px - p.x, envelopeY(pt.value, in: wr, zoom: track.view.verticalZoom) - p.y) < 6 { return .envelopePoint(track.id, c.id, index: i) }
                }
            }
            // Fade handles sit just under the header at the fade length. They are live only when drawn: on the
            // clip under the pointer and on selected clips (T-12).
            if fadeHandlesShown(for: c.id) {
                let fy = body.minY + hh + 6
                if hypot(x(c.start + c.fadeIn.length) - p.x, fy - p.y) < 7 { return .fadeHandle(track.id, c.id, fadeIn: true) }
                if hypot(x(c.end - c.fadeOut.length) - p.x, fy - p.y) < 7 { return .fadeHandle(track.id, c.id, fadeIn: false) }
            }
            // Edges, full height: drag trims; ⌥-drag changes speed (T-07).
            let edge: CGFloat = min(6, body.width / 4)
            if p.x <= body.minX + edge { return .trimEdge(track.id, c.id, left: true) }
            if p.x >= body.maxX - edge { return .trimEdge(track.id, c.id, left: false) }
            if hh > 0 && p.y < body.minY + hh { return .clipHeader(track.id, c.id) }
            if let sr = spec, sr.contains(p) { return .clipBody(track.id, c.id, spectrogram: true, channel: channel(at: p.y, in: sr, count: track.channelCount)) }
            if let wr = wave { return .clipBody(track.id, c.id, spectrogram: false, channel: channel(at: p.y, in: wr, count: track.channelCount)) }
            return .clipBody(track.id, c.id, spectrogram: false, channel: 0)
        }
        return .empty(track.id)
    }

    /// Fade handles are drawn (and live) on the clip under the pointer and on selected clips.
    func fadeHandlesShown(for id: ClipID) -> Bool {
        model.selection.clipIDs.contains(id) || timeline.hoverClipID == id
    }

    func channel(at y: CGFloat, in rect: CGRect, count: Int) -> Int {
        let n = max(count, 1)
        return min(max(Int((y - rect.minY) / max(rect.height / CGFloat(n), 1)), 0), n - 1)
    }
}
