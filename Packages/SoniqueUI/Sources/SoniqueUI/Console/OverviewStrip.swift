import SoniqueCore
import SoniqueRender
import SwiftUI

/// The whole project as one waveform in a 40 pt tray (§1.2): a Go to Start key, the
/// waveform band with a ruler row under it, a round Go to End key. On the band: the playhead needle, the time
/// selection, the loop region, marker flags on the ruler and the viewport window (drag it to scroll, drag its
/// edges to zoom) whenever the whole project is not in view. Click or drag elsewhere moves the playhead only.
struct OverviewStrip: View {
    @Bindable var model: DocumentModel
    let m: ConsoleMetrics
    @State private var image: CGImage?
    @State private var drag: DragKind?

    private enum DragKind { case scrub, viewport(startScroll: Double), leftEdge(fixedEnd: Double), rightEdge(fixedStart: Double) }

    private var duration: Double { max(model.project.duration, 1) }
    private var isEmpty: Bool { !model.hasAudioContent }
    private var band: CGRect { m.band }

    private func x(_ t: Double) -> CGFloat { band.minX + CGFloat(t / duration) * band.width }
    private func time(_ x: CGFloat) -> Double { min(max(Double((x - band.minX) / band.width), 0), 1) * duration }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Noir.trayShape.fill(Noir.tray)
                .frame(width: m.strip.width, height: m.strip.height)
            hairlines
            if let image, !isEmpty {
                Image(decorative: image, scale: 2)
                    .resizable()
                    .interpolation(.high)
                    .place(band)
                    .allowsHitTesting(false)
            }
            if !isEmpty {
                ranges
                viewport
                ruler
            }
            needle
            Color.clear
                .contentShape(Rectangle())
                .place(CGRect(x: m.startKey.maxX, y: 0, width: max(m.endKey.minX - m.startKey.maxX, 0), height: m.strip.height))
                .gesture(stripGesture)
            endKey(m.startKey, id: "transport.skipStart", glyph: "backward.end.fill", identifier: "strip.start")
            endKey(m.endKey, id: "transport.skipEnd", glyph: "forward.end.fill", identifier: "strip.end")
        }
        .frame(width: m.strip.width, height: m.strip.height, alignment: .topLeading)
        .coordinateSpace(.named("strip"))
        .onScrollWheel { dx, dy, precise in
            let d = abs(dx) > abs(dy) ? dx : dy
            model.timeline.scroll(byPoints: -Double(d) * (precise ? 1 : 12))
        }
        .help(isEmpty ? "The whole project appears here once it has audio" : "Click to move the playhead. Drag the window to scroll; drag its edges to zoom.")
        .task(id: "\(model.store.revision)-\(Int(band.width))-\(Int(band.height))") {
            image = WaveformThumbnail.overview(project: model.project, store: model.store.blocks,
                                               size: CGSize(width: band.width * 2, height: band.height * 2),
                                               color: SIMD4(0.66, 0.66, 0.68, 1), barStep: max(3 * m.s * 2, 4), barWidth: 2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Project overview")
    }

    // MARK: Layers

    /// The band's centre line; in an empty project it is the only thing on the band (a dim hairline).
    private var hairlines: some View {
        Rectangle().fill(isEmpty ? Noir.hairline : Noir.line)
            .place(CGRect(x: band.minX, y: band.midY - 0.5, width: band.width, height: 1))
            .allowsHitTesting(false)
    }

    /// The end keys: Go to Start and Go to End.
    private func endKey(_ r: CGRect, id: CommandID, glyph: String, identifier: String) -> some View {
        let p = CommandPresentation(id, document: model)
        return Button { AppController.shared.run(id, document: model) } label: {
            Image(systemName: glyph).font(.system(size: 11 * m.s, weight: .semibold)).foregroundStyle(Noir.ink)
        }
        .buttonStyle(NoirIconKeyStyle(size: r.width))
        .place(r)
        .help(p?.tooltip ?? "")
        .consoleHint(p?.statusText ?? "", model.hints)
        .accessibilityLabel(p?.title ?? "")
        .accessibilityIdentifier(identifier)
    }

    private var ranges: some View {
        let sel = model.selection
        return ZStack(alignment: .topLeading) {
            if !sel.isCursor {
                Rectangle().fill(Color.white.opacity(0.12))
                    .place(CGRect(x: x(sel.start), y: band.minY, width: max(x(sel.end) - x(sel.start), 1), height: band.height))
            }
            if let loop = model.project.loopRegion {
                Rectangle().fill(Noir.loopBand.opacity(model.project.isLooping ? 1 : 0.5))
                    .place(CGRect(x: x(loop.start), y: band.minY, width: max(x(loop.end) - x(loop.start), 2), height: 2.5))
            }
        }
        .allowsHitTesting(false)
    }

    private var viewportRect: CGRect {
        let tl = model.timeline
        let x0 = x(min(tl.scrollTime, duration)), x1 = x(min(tl.scrollTime + tl.visibleDuration, duration))
        return CGRect(x: x0, y: band.minY - 1 * m.s, width: max(x1 - x0, 6), height: band.height + 2 * m.s)
    }

    /// Hidden while the whole project is in view.
    private var showsViewport: Bool {
        model.timeline.visibleDuration < duration * 0.97 || model.timeline.scrollTime > duration * 0.01
    }

    private var viewport: some View {
        let r = viewportRect
        let shape = RoundedRectangle(cornerRadius: Noir.radiusTag, style: .continuous)
        return shape.fill(Color.white.opacity(0.06))
            .overlay(shape.strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
            .place(r)
            .opacity(showsViewport ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var ruler: some View {
        let row = m.rulerRow
        let font = m.font(9.5)
        let charW = font * 0.6
        let step = Self.niceStep(duration * Double(80 / max(band.width, 1)) * 1.0, minimum: duration / 400)
        let ticks = Array(stride(from: 0.0, through: duration, by: step))
        let labelRects: [CGRect] = ticks.map { t in
            let w = CGFloat(Self.clock(t, step: step).count) * charW
            return CGRect(x: x(t) - w / 2, y: row.minY, width: w, height: row.height)
        }
        let flags = model.project.tracks.flatMap(\.labels).map(\.start)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(ticks.enumerated()), id: \.offset) { i, t in
                let r = labelRects[i]
                if r.minX >= band.minX - charW * 2 && r.maxX <= band.maxX + charW {
                    Text(Self.clock(t, step: step)).font(Noir.label(font)).foregroundStyle(Noir.ink2).fixedSize()
                        .position(x: r.midX, y: row.midY)
                }
                // Small ticks between labels.
                ForEach(1..<4, id: \.self) { k in
                    let tx = x(t + step * Double(k) / 4)
                    if tx < band.maxX {
                        Rectangle().fill(Noir.ink3).place(CGRect(x: tx - 0.5, y: row.midY - 3 * m.s, width: 1, height: 6 * m.s))
                    }
                }
            }
            ForEach(Array(flags.enumerated()), id: \.offset) { _, t in
                let fx = Self.flagX(x(t), avoiding: labelRects, width: 8 * m.s)
                Image(systemName: "flag.fill").font(.system(size: max(7.5 * m.s, 7))).foregroundStyle(Noir.warn)
                    .position(x: fx, y: row.midY)
            }
        }
        .frame(width: m.strip.width, height: m.strip.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var needle: some View {
        TimelineView(.animation(paused: !model.isPlaying)) { _ in
            let nx = x(min(max(model.playheadTime, 0), duration))
            ZStack(alignment: .top) {
                Rectangle().fill(model.isRecording ? Noir.record : Noir.ink).frame(width: 2)
                Circle().fill(model.isRecording ? Noir.record : Noir.ink).frame(width: 6, height: 6)
            }
            .place(CGRect(x: nx - 3, y: band.minY - 3, width: 6, height: band.height + m.rulerRow.height + 3))
        }
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("Project overview")
        .accessibilityValue(Text(model.timeline.timeFormat.format(model.playheadTime, context: model.timeContext)))
        .accessibilityAdjustableAction { dir in
            let stepT = max(model.timeline.visibleDuration / 10, 1)
            model.seek(to: max(0, min(model.playheadTime + (dir == .increment ? stepT : -stepT), model.project.duration)))
        }
    }


    // MARK: Interaction

    private var stripGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("strip"))
            .onChanged { g in
                if drag == nil {
                    let p = g.startLocation
                    let vr = viewportRect
                    let headX = x(model.playheadTime)
                    if abs(p.x - headX) < 10 && p.y < band.minY {
                        drag = .scrub
                    } else if !showsViewport && g.translation == .zero {
                        return
                    } else if !showsViewport {
                        drag = .scrub
                    } else if abs(p.x - vr.minX) < 6 && vr.insetBy(dx: -6, dy: 0).contains(p) {
                        drag = .leftEdge(fixedEnd: model.timeline.scrollTime + model.timeline.visibleDuration)
                    } else if abs(p.x - vr.maxX) < 6 && vr.insetBy(dx: -6, dy: 0).contains(p) {
                        drag = .rightEdge(fixedStart: model.timeline.scrollTime)
                    } else if vr.contains(p) && g.translation != .zero {
                        drag = .viewport(startScroll: model.timeline.scrollTime)
                    } else if g.translation == .zero {
                        return
                    } else {
                        drag = .scrub
                    }
                }
                switch drag {
                case .scrub: model.seek(to: time(g.location.x))
                case let .viewport(start):
                    let dt = Double(g.translation.width / band.width) * duration
                    model.timeline.scrollTime = max(0, min(start + dt, duration))
                case let .leftEdge(end):
                    zoomVisible(from: min(time(g.location.x), end - 0.05), to: end)
                case let .rightEdge(start):
                    zoomVisible(from: start, to: max(time(g.location.x), start + 0.05))
                case nil: break
                }
            }
            .onEnded { g in
                if drag == nil { model.seek(to: time(g.location.x)) }
                drag = nil
            }
    }

    private func zoomVisible(from a: Double, to b: Double) {
        let tl = model.timeline
        tl.pointsPerSecond = (tl.visibleWidth / max(b - a, 0.01)).clamped(TimelineViewModel.minPointsPerSecond, TimelineViewModel.maxPointsPerSecond)
        tl.scrollTime = max(0, a)
    }

    // MARK: Helpers

    static func niceStep(_ raw: Double, minimum: Double = 0) -> Double {
        let want = max(raw, minimum)
        for s in [0.5, 1.0, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200] where s >= want { return s }
        return 7200
    }

    static func clock(_ t: Double, step: Double = 1) -> String {
        if step < 1 { return String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) }
        let s = Int(t.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }

    /// A flag's x on the ruler row, moved off any time label it would sit on.
    static func flagX(_ fx: CGFloat, avoiding labels: [CGRect], width: CGFloat) -> CGFloat {
        guard let hit = labels.first(where: { $0.insetBy(dx: -width / 2 - 2, dy: 0).contains(CGPoint(x: fx, y: $0.midY)) }) else { return fx }
        let left = hit.minX - width / 2 - 3, right = hit.maxX + width / 2 + 3
        return abs(fx - left) < abs(fx - right) ? left : right
    }
}
