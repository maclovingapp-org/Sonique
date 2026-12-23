import AppKit
import SoniqueCore
import SoniqueRender

/// Crisp vector/text layer over the Metal lanes: clip titles and badges, fades, envelopes,
/// labels, the time track, cursor, snap guides and rubber bands. The playhead is a separate
/// CALayer moved by a display link only while playing.
@MainActor
final class CanvasOverlayView: NSView {
    let model: DocumentModel
    weak var area: TrackAreaView?
    let playheadLayer = CALayer()
    private var displayLink: CADisplayLink?

    init(model: DocumentModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(playheadLayer)
        playheadLayer.backgroundColor = (model.isRecording ? Noir.recordNS : Noir.inkNS).cgColor
        playheadLayer.isHidden = true
        playheadLayer.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Reads (and thereby observes) the state the overlay draws.
    func captureState() {
        _ = model.project
        _ = model.selection
        _ = model.timeline.showEnvelopes
        _ = model.timeline.hoverTime
        _ = model.timeline.tool
        _ = model.timeline.hoverClipID
        _ = model.playheadPosition
        _ = model.timeline.scrollTime
        _ = model.timeline.pointsPerSecond
        if model.isPlaying { startPlayhead() } else { stopPlayhead() }
        if let id = model.editingLabelID, area?.laneView.editor == nil {
            Task { @MainActor [weak self] in self?.area?.laneView.beginLabelEdit(id) }
        }
    }

    // MARK: Playhead

    private func startPlayhead() {
        guard displayLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
        playheadLayer.isHidden = false
    }

    private func stopPlayhead() {
        displayLink?.invalidate()
        displayLink = nil
        // The playhead is always drawn, playing or not (§1.3).
        playheadLayer.isHidden = false
        positionPlayhead(model.playheadTime)
    }

    @objc private func tick() {
        guard model.isPlaying else { stopPlayhead(); return }
        let t = model.playheadTime
        followPlayhead(t)
        positionPlayhead(t)
    }

    private func positionPlayhead(_ t: Double) {
        let x = CGFloat(model.timeline.x(for: t))
        playheadLayer.frame = CGRect(x: x.rounded() - 0.5, y: 0, width: 1.5, height: bounds.height)
        playheadLayer.backgroundColor = (model.isRecording ? Noir.recordNS : Noir.inkNS).cgColor
    }

    /// Auto-scroll modes: pinned playhead (centre), page, smooth, off.
    private func followPlayhead(_ t: Double) {
        let tl = model.timeline
        let prefs = model.settings.prefs.playback
        if prefs.pinnedPlayhead {
            tl.scrollTime = max(0, t - tl.visibleDuration / 2)
            return
        }
        let r = tl.visibleRange
        switch prefs.autoScroll {
        case .off: break
        case .page: if t > r.end || t < r.start { tl.scrollTime = max(0, t - tl.visibleDuration * 0.02) }
        case .smooth: if t > r.start + r.duration * 0.66 { tl.scrollTime = max(0, t - r.duration * 0.66) }
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let area, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let offset = area.verticalOffset
        let geo = LaneGeometry(model: model, layout: area.layoutInfo)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: -offset)
        let visibleY = (offset - 20)...(offset + bounds.height + 20)
        for (t, lane) in zip(model.project.tracks, area.layoutInfo.lanes) where lane.maxY >= visibleY.lowerBound && lane.y <= visibleY.upperBound {
            switch t.kind {
            case .audio: drawAudioLane(t, lane: lane, geo: geo, ctx: ctx)
            case .label: drawLabelLane(t, lane: lane, geo: geo, ctx: ctx)
            case .time: drawTimeLane(t, lane: lane, geo: geo, ctx: ctx)
            }
        }
        ctx.restoreGState()
        drawGuides(area: area, geo: geo, ctx: ctx)
    }


    private func drawGuides(area: TrackAreaView, geo: LaneGeometry, ctx: CGContext) {
        let lv = area.laneView
        if let g = lv.snapGuide {
            let x = geo.x(g)
            ctx.setStrokeColor(Noir.warnNS.cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.strokeLineSegments(between: [CGPoint(x: x, y: 0), CGPoint(x: x, y: bounds.height)])
            ctx.setLineDash(phase: 0, lengths: [])
            let text = model.timeline.timeFormat.format(g, context: model.timeContext) as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold), .foregroundColor: Noir.keyOnInkNS]
            let size = text.size(withAttributes: attrs)
            let badge = CGRect(x: x + 4, y: 4, width: size.width + 10, height: size.height + 4)
            ctx.setFillColor(Noir.warnNS.cgColor)
            ctx.addPath(CGPath(roundedRect: badge, cornerWidth: 5, cornerHeight: 5, transform: nil))
            ctx.fillPath()
            text.draw(at: CGPoint(x: badge.minX + 5, y: badge.minY + 2), withAttributes: attrs)
        }
        if let r = lv.rubberBand {
            let rr = r.offsetBy(dx: 0, dy: r.minY == 0 ? 0 : -area.verticalOffset)
            ctx.setFillColor(Noir.inkNS.withAlphaComponent(0.12).cgColor)
            ctx.fill(rr)
            ctx.setStrokeColor(Noir.inkNS.withAlphaComponent(0.8).cgColor)
            ctx.stroke(rr, width: 1)
        }
        // The ghost clip of a file drop (T-59).
        if let d = model.timeline.dropPreview, let tid = d.trackID, let lane = area.layoutInfo.lane(for: tid) {
            let x = geo.x(d.time)
            let r = CGRect(x: x, y: lane.y - area.verticalOffset + 4, width: 120, height: lane.height - 8)
            ctx.setFillColor(Noir.inkNS.withAlphaComponent(0.10).cgColor)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.fillPath()
            ctx.setStrokeColor(Noir.inkNS.withAlphaComponent(0.6).cgColor)
            ctx.setLineDash(phase: 0, lengths: [5, 4])
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }
        // A small read-out at the pointer during every drag (T-54).
        if let r = lv.readout {
            let text = r.text as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: Noir.keyOnInkNS]
            let size = text.size(withAttributes: attrs)
            let at = CGPoint(x: min(r.point.x + 12, bounds.width - size.width - 14), y: max(r.point.y - area.verticalOffset - 26, 2))
            let badge = CGRect(x: at.x, y: at.y, width: size.width + 10, height: size.height + 4)
            ctx.setFillColor(Noir.inkNS.cgColor)
            ctx.addPath(CGPath(roundedRect: badge, cornerWidth: badge.height / 2, cornerHeight: badge.height / 2, transform: nil))
            ctx.fillPath()
            text.draw(at: CGPoint(x: badge.minX + 5, y: badge.minY + 2), withAttributes: attrs)
        }
        if model.timeline.effectiveTool == .split, let h = model.timeline.hoverTime {
            let x = geo.x(h)
            ctx.setStrokeColor(Noir.inkNS.withAlphaComponent(0.8).cgColor)
            ctx.setLineWidth(1)
            ctx.strokeLineSegments(between: [CGPoint(x: x, y: 0), CGPoint(x: x, y: bounds.height)])
        }
    }
}
