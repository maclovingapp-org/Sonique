import AppKit
import SoniqueCore
import SoniqueRender

extension CanvasOverlayView {
    /// The ink of a clip's title: light on most colours, near-black where light would be hard to read and on a
    /// selected clip's light strip.
    static func titleInk(on clip: NSColor, selected: Bool) -> NSColor {
        let c = clip.usingColorSpace(.sRGB) ?? clip
        if selected {
            return NSColor(srgbRed: c.redComponent * 0.35, green: c.greenComponent * 0.35, blue: c.blueComponent * 0.35, alpha: 1)
        }
        func lin(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let lum = 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
        return lum > 0.32 ? NoirTimelineFonts.darkInk : NoirTimelineFonts.ink
    }

    func drawAudioLane(_ t: Track, lane: TrackLayout.Lane, geo: LaneGeometry, ctx: CGContext) {
        let visible = model.timeline.visibleRange
        let hh = geo.headerHeight(t)
        let envelopeMode = model.timeline.showEnvelopes || NSEvent.modifierFlags.contains(.option)
        for c in t.clips where c.end >= visible.start && c.start <= visible.end {
            let body = geo.clipRect(c, lane: lane)
            // Header title + badges.
            if hh >= 10 && body.width > 24 {
                let header = CGRect(x: max(body.minX, 0), y: body.minY, width: body.maxX - max(body.minX, 0), height: hh)
                let base = SoniquePalette.nsColor(c.color, track: t.color)
                let ink = Self.titleInk(on: base, selected: model.selection.clipIDs.contains(c.id))
                let attrs: [NSAttributedString.Key: Any] = [.font: hh >= 18 ? NoirTimelineFonts.clip : NoirTimelineFonts.clipSmall, .foregroundColor: ink]
                var badges = [String]()
                if c.speed != 1 { badges.append(String(format: "×%.2f", c.speed)) }
                if c.stretch != 1 { badges.append(String(format: "%.0f%%", c.stretch * 100)) }
                if c.pitchCents != 0 { badges.append(String(format: "%+.1f st", c.pitchCents / 100)) }
                if c.needsRender(projectRate: model.project.sampleRate) && !c.hasValidCache(projectRate: model.project.sampleRate) { badges.append("Rendering…") }
                ctx.saveGState()
                ctx.clip(to: header.insetBy(dx: 6, dy: 0))
                let textY = header.midY - (hh >= 18 ? 7 : 6)
                (c.name as NSString).draw(at: CGPoint(x: header.minX + 7, y: textY), withAttributes: attrs)
                var right = header.maxX - 8
                if !badges.isEmpty {
                    let b = badges.joined(separator: "  ") as NSString
                    let sz = b.size(withAttributes: attrs)
                    right -= sz.width
                    b.draw(at: CGPoint(x: right, y: textY), withAttributes: attrs)
                    right -= 6
                }
                // A locked clip shows the SF Symbol padlock, as the track header does (T-51).
                if c.isLocked || t.isLocked, let lock = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Locked") {
                    let side: CGFloat = min(10, hh - 4)
                    let config = NSImage.SymbolConfiguration(pointSize: side, weight: .semibold).applying(.init(paletteColors: [ink]))
                    let img = lock.withSymbolConfiguration(config) ?? lock
                    img.draw(in: CGRect(x: right - side, y: header.midY - side / 2, width: side, height: side))
                }
                ctx.restoreGState()
            }
            let (wave, _) = geo.contentRects(t, body: body)
            // Fades: darkened wedge + handles on selected/hovered clips.
            if let wr = wave {
                drawFade(c, wave: wr, geo: geo, ctx: ctx, fadeIn: true)
                drawFade(c, wave: wr, geo: geo, ctx: ctx, fadeIn: false)
            }
            if geo.fadeHandlesShown(for: c.id) {
                let fy = body.minY + hh + 6
                for (x, on) in [(geo.x(c.start + c.fadeIn.length), c.fadeIn.length > 0), (geo.x(c.end - c.fadeOut.length), c.fadeOut.length > 0)] {
                    let r = CGRect(x: x - 4, y: fy - 4, width: 8, height: 8)
                    ctx.setFillColor((on ? NSColor.white : NSColor(white: 0.44, alpha: 1)).cgColor)
                    ctx.fillEllipse(in: r)
                    ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.5).cgColor)
                    ctx.strokeEllipse(in: r)
                }
            }
            // Envelope.
            if let wr = wave, envelopeMode || !c.envelope.points.isEmpty {
                drawEnvelope(c, track: t, wave: wr, geo: geo, ctx: ctx, showPoints: envelopeMode)
            }
            // Spectral brush strokes.
            if !c.spectralMask.isEmpty, let spec = geo.contentRects(t, body: body).spectrogram {
                let scale = FrequencyScale(t.view.spectrogram, sampleRate: model.project.sampleRate)
                ctx.setStrokeColor(NSColor.systemPink.withAlphaComponent(0.9).cgColor)
                ctx.setLineDash(phase: 0, lengths: [3, 2])
                for m in c.spectralMask {
                    let x0 = geo.x(c.sourceStart + m.startTime), x1 = geo.x(c.sourceStart + m.endTime)
                    let y0 = spec.minY + scale.y(forHz: m.highHz, height: spec.height)
                    let y1 = spec.minY + scale.y(forHz: m.lowHz, height: spec.height)
                    ctx.stroke(CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0), width: 1)
                }
                ctx.setLineDash(phase: 0, lengths: [])
            }
        }
    }

    private func drawFade(_ c: Clip, wave: CGRect, geo: LaneGeometry, ctx: CGContext, fadeIn: Bool) {
        let f = fadeIn ? c.fadeIn : c.fadeOut
        guard f.length > 0 else { return }
        let x0 = fadeIn ? geo.x(c.start) : geo.x(c.end - f.length)
        let x1 = fadeIn ? geo.x(c.start + f.length) : geo.x(c.end)
        guard x1 - x0 > 1 else { return }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x0, y: wave.minY))
        let steps = max(Int(x1 - x0) / 3, 8)
        for i in 0...steps {
            let u = Double(i) / Double(steps)
            let g = f.shape.gain(fadeIn ? u : 1 - u)
            path.addLine(to: CGPoint(x: x0 + (x1 - x0) * CGFloat(u), y: wave.minY + wave.height * CGFloat(1 - g)))
        }
        path.addLine(to: CGPoint(x: x1, y: wave.minY))
        path.closeSubpath()
        ctx.addPath(path)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.fillPath()
    }

    private func drawEnvelope(_ c: Clip, track: Track, wave: CGRect, geo: LaneGeometry, ctx: CGContext, showPoints: Bool) {
        let x0 = max(geo.x(c.start), -2), x1 = min(geo.x(c.end), bounds.width + 2)
        guard x1 > x0 else { return }
        let zoom = track.view.verticalZoom
        let top = CGMutablePath(), bottom = CGMutablePath()
        var first = true
        var x = x0
        while x <= x1 {
            let v = c.envelope.value(at: c.localTime(at: geo.t(x)))
            let y = geo.envelopeY(v, in: wave, zoom: zoom)
            let yb = wave.midY + (wave.midY - y)
            if first {
                top.move(to: CGPoint(x: x, y: y))
                bottom.move(to: CGPoint(x: x, y: yb))
                first = false
            } else {
                top.addLine(to: CGPoint(x: x, y: y))
                bottom.addLine(to: CGPoint(x: x, y: yb))
            }
            x += 2
        }
        ctx.setStrokeColor(Noir.inkNS.withAlphaComponent(showPoints ? 0.95 : 0.55).cgColor)
        ctx.setLineWidth(showPoints ? 1.5 : 1)
        ctx.addPath(top)
        ctx.addPath(bottom)
        ctx.strokePath()
        guard showPoints else { return }
        for p in c.envelope.points {
            let px = geo.x(c.sourceStart + p.time)
            guard px >= x0 - 4 && px <= x1 + 4 else { continue }
            let py = geo.envelopeY(p.value, in: wave, zoom: zoom)
            let r = CGRect(x: px - 4, y: py - 4, width: 8, height: 8)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: r)
            ctx.setStrokeColor(Noir.inkNS.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: r)
        }
    }

    func drawLabelLane(_ t: Track, lane: TrackLayout.Lane, geo: LaneGeometry, ctx: CGContext) {
        // Labels: a flag edge and the name on a grey tag; a selected label gets a white outline,
        // not a white fill.
        let visible = model.timeline.visibleRange
        let ink = Noir.inkNS
        let tag = NSColor(srgbRed: 0x45 / 255, green: 0x45 / 255, blue: 0x4A / 255, alpha: 1)
        let attrs: [NSAttributedString.Key: Any] = [.font: NoirTimelineFonts.label, .foregroundColor: ink]
        for l in t.labels where l.end >= visible.start - 1 && l.start <= visible.end + 1 {
            let (region, bubble) = geo.labelRects(l, lane: lane)
            let selected = model.selection.labelIDs.contains(l.id)
            if !l.isPoint {
                ctx.setFillColor(NSColor.white.withAlphaComponent(selected ? 0.16 : 0.07).cgColor)
                ctx.fill(region.insetBy(dx: 0, dy: 2))
            }
            ctx.setFillColor(ink.withAlphaComponent(0.7).cgColor)
            ctx.fill(CGRect(x: region.minX - 0.5, y: lane.y + 2, width: 2, height: lane.height - 4))
            if !l.isPoint {
                ctx.setFillColor(ink.withAlphaComponent(0.25).cgColor)
                ctx.fill(CGRect(x: region.maxX - 1, y: lane.y + 2, width: 1, height: lane.height - 4))
            }
            let path = CGPath(roundedRect: bubble, cornerWidth: 3, cornerHeight: 3, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(tag.cgColor)
            ctx.fillPath()
            if selected {
                ctx.addPath(CGPath(roundedRect: bubble.insetBy(dx: 0.75, dy: 0.75), cornerWidth: 3, cornerHeight: 3, transform: nil))
                ctx.setStrokeColor(ink.cgColor)
                ctx.setLineWidth(1.5)
                ctx.strokePath()
            }
            let a = attrs
            ctx.saveGState()
            ctx.clip(to: bubble.insetBy(dx: 6, dy: 0))
            (l.text.isEmpty ? " " : l.text as NSString).draw(at: CGPoint(x: bubble.minX + 8, y: bubble.minY + 3), withAttributes: a)
            ctx.restoreGState()
        }
    }

    func drawTimeLane(_ t: Track, lane: TrackLayout.Lane, geo: LaneGeometry, ctx: CGContext) {
        let y100 = geo.timeTrackY(100, track: t, lane: lane)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.4).cgColor)
        ctx.setLineDash(phase: 0, lengths: [2, 3])
        ctx.strokeLineSegments(between: [CGPoint(x: 0, y: y100), CGPoint(x: bounds.width, y: y100)])
        ctx.setLineDash(phase: 0, lengths: [])
        let path = CGMutablePath()
        var x: CGFloat = 0
        while x <= bounds.width {
            let v = t.timeEnvelope.value(at: geo.t(x))
            let y = geo.timeTrackY(v, track: t, lane: lane)
            if x == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            x += 3
        }
        ctx.addPath(path)
        ctx.setStrokeColor(Noir.inkNS.cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokePath()
        for p in t.timeEnvelope.points {
            let r = CGRect(x: geo.x(p.time) - 4, y: geo.timeTrackY(p.value, track: t, lane: lane) - 4, width: 8, height: 8)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: r)
            ctx.setStrokeColor(Noir.inkNS.cgColor)
            ctx.strokeEllipse(in: r)
        }
        let label = String(format: "%.0f%% … %.0f%%", t.timeEnvelope.minValue, t.timeEnvelope.maxValue) as NSString
        label.draw(at: CGPoint(x: 6, y: lane.y + 4), withAttributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.tertiaryLabelColor])
    }
}

/// Fonts for text drawn into the timeline overlay, created once.
@MainActor
enum NoirTimelineFonts {
    static let clip = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let clipSmall = NSFont.systemFont(ofSize: 9.5, weight: .medium)
    static let label = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let ink = NSColor(srgbRed: 0.97, green: 0.98, blue: 0.97, alpha: 1)
    static let darkInk = NSColor(srgbRed: 0.08, green: 0.07, blue: 0.02, alpha: 1)
}
