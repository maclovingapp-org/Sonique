import AppKit
import SoniqueCore
import SoniqueDSP
import SoniqueRender

/// Receives every mouse/keyboard event over the lanes and turns it into edits.
@MainActor
final class LaneInteractionView: NSView {
    enum Drag {
        case none
        case selecting(anchorTime: Double, anchorLane: Int, spectral: Bool, anchorHz: Double?, trackID: TrackID)
        case adjustingSelection(left: Bool)
        case movingClips(ids: Set<ClipID>, grabTime: Double, grabLane: Int, origin: [ClipID: Double], moved: Bool)
        case trimming(ClipID, left: Bool)
        case stretching(ClipID, left: Bool)
        case fading(ClipID, fadeIn: Bool)
        case envelope(ClipID, index: Int, curveMode: Bool, startY: CGFloat, startCurve: Double)
        case label(LabelID, part: LaneHit.LabelPart, grabTime: Double, start: Double, end: Double, moved: Bool)
        case timePoint(TrackID, index: Int)
        case resizingLane(TrackID, startY: CGFloat, startHeight: Double)
        case drawing(DrawState)
        case brushing(ClipID, trackID: TrackID, startTime: Double, startHz: Double)
        case zoomRect(startX: CGFloat)
        case trimTool(anchorTime: Double, anchorLane: Int, anchorX: CGFloat, moved: Bool)
        /// Mouse is down; below the 4 pt threshold it is still a click (T-06).
        case pending(origin: CGPoint, hit: LaneHit, flags: NSEvent.ModifierFlags)
    }

    let model: DocumentModel
    weak var area: TrackAreaView?
    var drag: Drag = .none
    var baseProject: Project?
    /// Time the active snap guide is drawn at (overlay).
    var snapGuide: Double?
    /// The read-out drawn at the pointer during a drag ("+0.25 s", "Fade in 0.35 s").
    var readout: (text: String, point: CGPoint)?
    /// Live rectangle for zoom/brush drags (lane coordinates).
    var rubberBand: CGRect?
    var editor: InlineTextEditor?
    var autoScrollTimer: Timer?
    var lastDropLine: String?
    var lastDragPoint: CGPoint?
    private var trackingArea: NSTrackingArea?
    var accessibleClips: [ClipID: AccessibleTimelineClip] = [:]

    init(model: DocumentModel) {
        self.model = model
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Audio clips")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    /// The first click on a background window only brings it forward; it never edits (T-16).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    /// Every drag starts only after the pointer moves this far from mouse-down (T-06).
    static let dragThreshold: CGFloat = 4

    var layout: TrackLayout { area?.layoutInfo ?? TrackLayout(project: model.project) }
    var geometry: LaneGeometry { LaneGeometry(model: model, layout: layout) }
    var timeline: TimelineViewModel { model.timeline }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(t)
        trackingArea = t
    }

    func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    /// The lanes own the keyboard when a project opens (T-18).
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let w = window else { return }
        w.initialFirstResponder = self
        Task { @MainActor [weak self] in
            guard let self, let w = self.window, !(w.firstResponder is NSText) else { return }
            w.makeFirstResponder(self)
        }
    }

    var envelopeMode: Bool { timeline.showEnvelopes || NSEvent.modifierFlags.contains(.option) }

    // MARK: Snapping

    /// Snaps `t` to the grid, or to clip/label edges, cursor and playhead within 6 pt.
    /// Snaps `t` to clip and marker edges and the playhead (within 6 pt) and to the Snap grid; when both
    /// apply, the nearest wins (T-45). Holding ⌃ during a drag turns snapping off (the status line says so).
    func snap(_ t: Double, excluding: Set<ClipID> = []) -> Double {
        let tl = timeline
        guard !NSEvent.modifierFlags.contains(.control) else { snapGuide = nil; return max(0, t) }
        var candidates: [Double] = []
        if tl.snap != .off { candidates.append(tl.snap.snap(t, model.timeContext)) }
        if model.settings.prefs.behaviors.snapToClipsAndLabels {
            let tolerance = 6 / tl.pointsPerSecond
            if let e = SelectionOps.snapToEdges(model.project, t, tolerance: tolerance, excluding: excluding) { candidates.append(e) }
            for c in [model.playheadTime] where abs(c - t) < tolerance { candidates.append(c) }
        }
        let best = candidates.min { abs($0 - t) < abs($1 - t) }
        snapGuide = best
        if best != nil { model.hints.setHover("Hold ⌃ to turn off snapping", active: true) }
        return max(0, best ?? t)
    }

    // MARK: Mouse

    override func mouseMoved(with event: NSEvent) {
        let p = point(event)
        timeline.hoverTime = geometry.t(p.x)
        let clip: ClipID? = switch geometry.hit(at: p, envelopeMode: envelopeMode) {
        case let .clipHeader(_, c), let .clipBody(_, c, _, _), let .trimEdge(_, c, _), let .stretchEdge(_, c, _), let .fadeHandle(_, c, _), let .envelopePoint(_, c, _): c
        default: nil
        }
        if timeline.hoverClipID != clip { timeline.hoverClipID = clip }
        updateCursor(at: p)
        if timeline.tool == .split || timeline.effectiveTool == .split { area?.overlay.needsDisplay = true }
    }

    /// Modifier keys change the cursor and the overlay at once, without moving the mouse (T-56).
    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        if let w = window { updateCursor(at: convert(w.mouseLocationOutsideOfEventStream, from: nil)) }
        area?.overlay.needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        timeline.hoverTime = nil
        timeline.hoverClipID = nil
        NSCursor.arrow.set()
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor(at: point(event)) }

    func updateCursor(at p: CGPoint) {
        switch timeline.effectiveTool {
        case .split: ToolCursors.split.set(); return
        case .zoom: (NSEvent.modifierFlags.contains(.shift) ? ToolCursors.zoomOut : ToolCursors.zoomIn).set(); return
        case .draw:
            if case .clipBody(_, _, true, _) = geometry.hit(at: p, envelopeMode: false) { ToolCursors.brush.set() } else { ToolCursors.draw.set() }
            return
        case .trim, .selection: break
        }
        switch geometry.hit(at: p, envelopeMode: envelopeMode) {
        case .trimEdge, .stretchEdge: (NSEvent.modifierFlags.contains(.option) ? ToolCursors.stretch : NSCursor.resizeLeftRight).set()
        case .fadeHandle: ToolCursors.fade.set()
        case .envelopePoint: NSCursor.pointingHand.set()
        case .selectionEdge, .label(_, _, .leftEdge), .label(_, _, .rightEdge): NSCursor.resizeLeftRight.set()
        case .clipHeader, .label(_, _, .text): NSCursor.openHand.set()
        case .laneResize: NSCursor.resizeUpDown.set()
        case let .clipBody(tid, cid, spectral, _):
            if envelopeMode && !spectral && nearEnvelope(tid, cid, at: p) { ToolCursors.envelope.set() }
            else if timeline.moveClipsByDefault != NSEvent.modifierFlags.contains(.command) { NSCursor.openHand.set() }
            else { NSCursor.crosshair.set() }
        default: NSCursor.crosshair.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        // A click in the timeline closes an open drawer, like clicking outside a popover (P-06).
        if model.panels.collapseDrawers() { return }
        editor?.commit()
        let p = point(event)
        // No edits from the lanes while a sheet is open, a task runs or a recording is in progress (C-03).
        if let reason = model.editingBlockedReason {
            model.toast(reason, style: .warning)
            return
        }
        baseProject = model.project
        snapGuide = nil
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        let hit = geometry.hit(at: p, envelopeMode: envelopeMode)
        switch timeline.effectiveTool {
        case .split: splitTool(at: p, hit: hit); return
        case .zoom: drag = .zoomRect(startX: p.x); return
        case .trim:
            // A plain click never trims: the old selection is cleared and only a real drag trims (T-05).
            let lane = layout.lane(atY: p.y)?.index ?? 0
            let t = snap(geometry.t(p.x))
            model.select { _, s in s.setCursor(t); s.clipIDs = []; s.labelIDs = [] }
            drag = .trimTool(anchorTime: t, anchorLane: lane, anchorX: p.x, moved: false)
            return
        case .draw:
            if case let .clipBody(tid, cid, spectral, ch) = hit {
                if spectral { beginBrush(tid, cid, at: p) } else { beginDrawing(tid, cid, channel: ch, at: p) }
                return
            }
        case .selection: break
        }
        mouseDownSelectionTool(p, hit: hit, event: event)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        edgeScroll(p)
        continueDrag(to: p, event: event)
        area?.overlay.needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let p = point(event)
        stopAutoScroll()
        model.hints.setHover("Hold ⌃ to turn off snapping", active: false)
        endDrag(at: p, event: event)
        drag = .none
        snapGuide = nil
        rubberBand = nil
        baseProject = nil
        area?.overlay.needsDisplay = true
        updateCursor(at: p)
    }

    /// Scrolls the timeline while a drag holds the pointer near the left or right edge, also while the
    /// pointer rests there (T-47).
    func edgeScroll(_ p: CGPoint) {
        if case .none = drag { stopAutoScroll(); return }
        if case .pending = drag { return }
        let w = CGFloat(timeline.visibleWidth)
        let dx: CGFloat = p.x > w - 20 ? min(p.x - (w - 20), 40) : (p.x < 20 ? max(p.x - 20, -40) : 0)
        guard dx != 0 else { stopAutoScroll(); return }
        lastDragPoint = p
        guard autoScrollTimer == nil else { return }
        autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let q = self.lastDragPoint else { return }
                let w = CGFloat(self.timeline.visibleWidth)
                let d: CGFloat = q.x > w - 20 ? min(q.x - (w - 20), 40) : (q.x < 20 ? max(q.x - 20, -40) : 0)
                guard d != 0, let e = NSApp.currentEvent else { self.stopAutoScroll(); return }
                self.timeline.scroll(byPoints: Double(d))
                self.continueDrag(to: q, event: e)
                self.area?.overlay.needsDisplay = true
            }
        }
    }

    func stopAutoScroll() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        lastDragPoint = nil
    }

    override func scrollWheel(with event: NSEvent) {
        let f = event.modifierFlags
        if f.contains(.command) || f.contains(.control) {
            let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
            timeline.zoom(by: pow(1.01, Double(dy)), anchorX: Double(point(event).x))
            return
        }
        if f.contains(.option), let lane = layout.lane(atY: point(event).y), let t = model.project.track(id: lane.trackID), t.kind == .audio {
            let dy = Double(event.scrollingDeltaY)
            model.setTrackFlag(t.id) { $0.view.verticalZoom = min(max($0.view.verticalZoom * pow(1.02, -dy), 0.02), 1) }
            return
        }
        let dx = event.hasPreciseScrollingDeltas ? event.scrollingDeltaX : event.scrollingDeltaX * 10
        let horizontalDominant = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        if f.contains(.shift) && !horizontalDominant {
            timeline.scroll(byPoints: -Double(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 1 : 10))
            return
        }
        if horizontalDominant {
            timeline.scroll(byPoints: -Double(dx))
            return
        }
        super.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        timeline.zoom(by: 1 + Double(event.magnification), anchorX: Double(point(event).x))
    }

    override func smartMagnify(with event: NSEvent) {
        if !model.selection.isCursor { timeline.zoom(to: model.selection.range) } else { model.fitToWidth() }
    }
}
