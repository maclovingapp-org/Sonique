import SoniqueCore
import SwiftUI

/// The timeline ruler above the lanes, in two rows: the times, filled gold where the loop is, over the ticks and
/// the playhead's head. Also the selection band, punch markers and the hover line. Click moves the playhead, double-click plays from there,
/// ⌥-drag makes a loop and the loop bar's ends can be dragged.
struct TimeRulerView: View {
    @Bindable var model: DocumentModel
    @State private var loopDragMode: LoopDrag?
    @State private var lastClick: (time: Date, x: CGFloat)?
    private enum LoopDrag { case create(anchor: Double), moveStart, moveEnd, move(offset: Double) }
    static let height: CGFloat = 40
    /// The upper row: the times and the loop.
    static let bandHeight: CGFloat = 20

    var body: some View {
        let tl = model.timeline
        let project = model.project
        let ctx = model.timeContext
        Canvas { g, size in
            let range = TimeRange(tl.scrollTime, tl.scrollTime + Double(size.width) / tl.pointsPerSecond)
            // Selection band.
            if !model.selection.isCursor {
                let x0 = tl.x(for: model.selection.start), x1 = tl.x(for: model.selection.end)
                g.fill(Path(CGRect(x: x0, y: 0, width: max(x1 - x0, 1), height: size.height)), with: .color(Color.white.opacity(0.1)))
            }
            // The loop: gold over the times while it is on, grey while it is off.
            let loop = project.loopRegion
            if let loop {
                let x0 = tl.x(for: loop.start), x1 = tl.x(for: loop.end)
                g.fill(Path(CGRect(x: x0, y: 0, width: max(x1 - x0, 2), height: Self.bandHeight)), with: .color(project.isLooping ? Noir.loopBand : Noir.keyPressed))
            }
            // Punch markers (recording).
            if let punch = project.punchRegion {
                for t in [punch.start, punch.end] {
                    let x = tl.x(for: t)
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: size.height))
                    p.addLine(to: CGPoint(x: x - 5, y: size.height - 8))
                    p.addLine(to: CGPoint(x: x + 5, y: size.height - 8))
                    p.closeSubpath()
                    g.fill(p, with: .color(Noir.record.opacity(0.85)))
                }
            }
            // Ticks.
            for tick in TimelineGrid.ticks(range: range, pps: tl.pointsPerSecond, format: tl.timeFormat, context: ctx) {
                let x = (tick.time - tl.scrollTime) * tl.pointsPerSecond
                let onGold = project.isLooping && (loop.map { tick.time >= $0.start - 1e-9 && tick.time < $0.end - 1e-9 } ?? false)
                if tick.level == 0 {
                    g.fill(Path(CGRect(x: x, y: 0, width: 1, height: Self.bandHeight)), with: .color(onGold ? Color.black.opacity(0.55) : Noir.ink3.opacity(0.7)))
                    g.fill(Path(CGRect(x: x, y: Self.bandHeight, width: 1, height: size.height - Self.bandHeight)), with: .color(Noir.ink3.opacity(0.45)))
                } else {
                    g.fill(Path(CGRect(x: x, y: size.height - 7, width: 1, height: 6)), with: .color(Noir.ink3.opacity(0.6)))
                }
                if let label = tick.label {
                    g.draw(Text(label).font(Noir.label(11, .medium)).foregroundStyle(onGold ? Color.black : Noir.ink2),
                           at: CGPoint(x: x + 5, y: Self.bandHeight / 2), anchor: .leading)
                }
            }
            // Hover line (the playhead is drawn by its marker).
            if let h = tl.hoverTime {
                let hx = tl.x(for: h)
                g.fill(Path(CGRect(x: hx, y: 0, width: 1, height: size.height)), with: .color(Color.white.opacity(0.3)))
            }
            g.fill(Path(CGRect(x: 0, y: size.height - 1, width: size.width, height: 1)), with: .color(Noir.line))
        }
        .frame(height: TimeRulerView.height)
        .overlay(alignment: .topLeading) { PlayheadRulerMarker(model: model) }
        .overlay(alignment: .topLeading) { loopTag }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case let .active(p): tl.hoverTime = tl.time(forX: p.x)
            case .ended: tl.hoverTime = nil
            }
        }
        .gesture(dragGesture)
        .contextMenu { rulerMenu }
        .help("Click to move the playhead. Double-click to play from there. ⌥-drag to make a loop; drag the loop bar's ends to change it.")
        .accessibilityElement()
        .accessibilityLabel("Timeline ruler")
        .accessibilityValue(model.timeline.timeFormat.format(model.playheadTime, context: ctx))
        .accessibilityHint("Click to move the playhead, double-click to play from there, Option-drag to make a loop.")
        .accessibilityAction(named: "Play from the playhead") { model.quickPlay(from: model.playheadTime) }
    }

    /// A close key at the loop's end.
    @ViewBuilder private var loopTag: some View {
        if let loop = model.project.loopRegion {
            let x0 = model.timeline.x(for: loop.start), x1 = model.timeline.x(for: loop.end)
            let width = CGFloat(model.timeline.visibleWidth)
            if x1 - x0 > 44, x0 < width, x1 > 0 {
                Button { model.store.updateWithoutUndo(marksDocument: false) { $0.loopRegion = nil; $0.isLooping = false } } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        .foregroundStyle(model.project.isLooping ? Color.black.opacity(0.75) : Noir.ink)
                        .frame(width: 24, height: Self.bandHeight).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove the loop")
                .accessibilityLabel("Remove the loop")
                .offset(x: max(min(x1, width) - 26, x0 + 2))
            }
        }
    }

    private func snapped(_ t: Double) -> Double { model.timeline.snap.snap(max(0, t), model.timeContext) }

    /// What a press on the ruler starts: a loop edit when it lands on the loop bar or ⌥ is held,
    /// otherwise a playhead move.
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let tl = model.timeline
                let t = snapped(tl.time(forX: v.location.x))
                // A press that doesn't move is a click, also on the loop: it moves the playhead.
                if loopDragMode == nil, abs(v.translation.width) > 3 {
                    let startT = tl.time(forX: v.startLocation.x)
                    if let loop = model.project.loopRegion, v.startLocation.y < Self.bandHeight {
                        let tolerance = 5 / tl.pointsPerSecond
                        if abs(startT - loop.start) < tolerance { loopDragMode = .moveStart }
                        else if abs(startT - loop.end) < tolerance { loopDragMode = .moveEnd }
                        else if loop.contains(startT) { loopDragMode = .move(offset: startT - loop.start) }
                    }
                    if loopDragMode == nil && NSEvent.modifierFlags.contains(.option) {
                        loopDragMode = .create(anchor: snapped(startT))
                    }
                }
                guard let mode = loopDragMode else {
                    // A plain drag moves the playhead with the pointer.
                    if abs(v.translation.width) > 3 { model.seek(to: t) }
                    return
                }
                model.store.updateWithoutUndo { p in
                    let old = p.loopRegion ?? TimeRange(t, t)
                    switch mode {
                    case let .create(anchor): p.loopRegion = TimeRange(anchor, t)
                    case .moveStart: p.loopRegion = TimeRange(t, old.end)
                    case .moveEnd: p.loopRegion = TimeRange(old.start, t)
                    case let .move(off): p.loopRegion = TimeRange(max(0, t - off), max(0, t - off) + old.duration)
                    }
                    if case .create = mode { p.isLooping = true }
                }
            }
            .onEnded { v in
                defer { loopDragMode = nil }
                if loopDragMode == nil {
                    let t = snapped(model.timeline.time(forX: v.location.x))
                    let now = Date()
                    if let last = lastClick, now.timeIntervalSince(last.time) < NSEvent.doubleClickInterval, abs(last.x - v.location.x) < 6 {
                        model.quickPlay(from: t)
                        lastClick = nil
                    } else {
                        model.seek(to: t)
                        lastClick = (now, v.location.x)
                    }
                } else if let l = model.project.loopRegion, l.duration < 0.001 {
                    model.store.updateWithoutUndo { $0.loopRegion = nil }
                }
            }
    }

    /// The ruler's menu: registry names and rules, no dead switches (T-41).
    @ViewBuilder private var rulerMenu: some View {
        Picker("Time Format", selection: Bindable(model.timeline).timeFormat) {
            ForEach(TimeFormat.allCases) { Text($0.rawValue).tag($0) }
        }
        Picker("Snap", selection: Bindable(model.timeline).snap) {
            ForEach(SnapMode.everyday) { Text($0.menuTitle).tag($0) }
        }
        NoirMenuSeparator()
        ForEach(["transport.loop", "transport.setLoopToSelection", "transport.clearLoop", "-", "view.pinnedPlayhead"], id: \.self) { raw in
            if raw == "-" { NoirMenuSeparator() } else { RegistryMenuRow(id: CommandID(raw), model: model) }
        }
    }
}

/// A SwiftUI menu row for a registered command: registry title, check mark and enablement.
struct RegistryMenuRow: View {
    let id: CommandID
    let model: DocumentModel

    var body: some View {
        if let p = CommandPresentation(id, document: model) {
            Button { AppController.shared.run(id, document: model) } label: {
                if p.isChecked { Label(p.title, systemImage: "checkmark") } else { Text(p.title) }
            }
            .disabled(!p.isEnabled)
        }
    }
}

/// The playhead's head on the ruler: a grey shield, red while recording. Animates only while playing.
struct PlayheadRulerMarker: View {
    @Bindable var model: DocumentModel

    var body: some View {
        if model.isPlaying || model.isRecording {
            TimelineView(.animation) { _ in marker }
        } else {
            marker
        }
    }

    private var marker: some View {
        let x = model.timeline.x(for: model.playheadTime)
        let top = TimeRulerView.bandHeight - 1
        return ZStack(alignment: .topLeading) {
            PlayheadShield()
                .fill(model.isRecording ? Noir.record : Color(hex: 0x8B8B8F))
                .overlay(PlayheadShield().stroke(Color.white.opacity(0.75), lineWidth: 1))
                .frame(width: 13, height: TimeRulerView.height - top - 1)
                .offset(x: x - 6.5, y: top)
        }
        .allowsHitTesting(false)
        .opacity(model.isPlaying || model.playheadVisibleWhenStopped ? 1 : 0)
    }
}

/// A rounded rectangle that comes to a point at the bottom.
struct PlayheadShield: Shape {
    func path(in r: CGRect) -> Path {
        let shoulder = r.maxY - r.width * 0.5, c: CGFloat = 3
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: shoulder))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.midX, y: r.minY), radius: c)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: shoulder), radius: c)
        p.addLine(to: CGPoint(x: r.maxX, y: shoulder))
        p.closeSubpath()
        return p
    }
}
