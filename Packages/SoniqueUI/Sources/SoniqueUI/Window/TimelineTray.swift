import SoniqueCore
import SwiftUI

/// The timeline: the ruler with + Track ▾ in its corner, the track headers and lanes, and a 28 pt footer with the
/// status line, the horizontal scroller and the zoom controls. Nothing floats over the lanes (T-43).
struct TimelineTray: View {
    @Bindable var model: DocumentModel
    /// False while the expanded console is open: it has the status line.
    var showsStatus = true
    /// Closes the expanded console; nil while the bottom bar shows.
    var collapseConsole: (() -> Void)?
    static let footerHeight: CGFloat = 28

    var body: some View {
        let header = CGFloat(model.timeline.headerColumnWidth)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                AddTrackCorner(model: model)
                    .frame(width: header, height: TimeRulerView.height)
                TimeRulerView(model: model)
            }
            .background(Noir.tray)
            TrackAreaRepresentable(model: model)
                .background { Noir.lane.padding(.leading, header) }
                .overlay(alignment: .bottom) { BottomFade(model: model).padding(.leading, header) }
                .overlay {
                    if model.showsGettingStarted {
                        EmptyProjectView(model: model)
                            .padding(.leading, model.project.tracks.isEmpty ? 0 : header)
                    }
                }
            TimelineFooter(model: model, showsStatus: showsStatus, collapseConsole: collapseConsole)
                .frame(height: Self.footerHeight)
        }
        .overlay(alignment: .topLeading) { HeaderDivider(model: model).padding(.leading, header - 4).padding(.bottom, Self.footerHeight) }
        .background(Noir.tray)
        .clipped()
        .environment(\.noirSurface, .tray)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Timeline")
    }
}

/// The ruler's corner, over the track headers: + Track ▾.
struct AddTrackCorner: View {
    @Bindable var model: DocumentModel

    var body: some View {
        HStack(spacing: 0) {
            CommandMenuButton(title: "Add Track", nodes: { TimelineFooter.addTrackNodes }) {
                HStack(spacing: 7) {
                    Image(systemName: "plus").font(.system(size: 15, weight: .regular))
                    Text("Track").font(Noir.label(12))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Noir.ink2)
                }
                .foregroundStyle(Noir.ink)
                .padding(.horizontal, 8)
                .frame(height: Noir.heightRegular)
                .contentShape(Rectangle())
            }
            .fixedSize()
            .help("Add a track")
            .accessibilityIdentifier("timeline.addTrack")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .bottom) { Rectangle().fill(Noir.line).frame(height: 1) }
        .overlay(alignment: .trailing) { Rectangle().fill(Noir.seam).frame(width: 1) }
    }
}

/// Under the lanes: the status line, the horizontal scroller, the zoom controls.
struct TimelineFooter: View {
    @Bindable var model: DocumentModel
    var showsStatus = true
    var collapseConsole: (() -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if showsStatus { FooterStatus(model: model) } else { Color.clear.frame(height: 1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HorizontalOverlayScroller(model: model)
                .frame(minWidth: 120, maxWidth: .infinity)
                .padding(.horizontal, 12)
            ZoomTray(model: model)
                .padding(.trailing, 6)
            if let collapseConsole {
                Button(action: collapseConsole) { Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(NoirIconKeyStyle(size: 24, isPlain: true))
                    .padding(.trailing, 8)
                    .help("Show the compact transport")
                    .accessibilityLabel("Compact transport")
            }
        }
        .background(Noir.tray)
        .overlay(alignment: .top) { Rectangle().fill(Noir.line).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Timeline footer")
    }

    /// Audio Track, Stereo Audio Track, Marker Track, Advanced ▸ Time Track (T-32).
    static var addTrackNodes: [MenuNode] {
        MainMenuBuilder.ids(["tracks.addMono", "tracks.addStereo", "tracks.addLabel"]) + [.separator, .submenu("Advanced", MainMenuBuilder.ids(["tracks.addTime"]))]
    }
}

/// What happened, why something can't happen, or what to do next: the window's one line of guidance (§1.8).
private struct FooterStatus: View {
    @Bindable var model: DocumentModel

    private var guidance: String {
        if model.timeline.tool != .selection { return model.timeline.tool.instruction }
        return model.statusGuidance(compact: model.timeline.compactHeaders)
    }

    var body: some View {
        let text = model.hints.current ?? guidance
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(model.hints.blocked != nil ? Noir.warn : Noir.ink2)
            .lineLimit(1).truncationMode(.tail)
            .padding(.leading, 12)
            .help(text)
            .accessibilityElement()
            .accessibilityLabel("Status")
            .accessibilityValue(Text(text))
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier("deck.status")
    }
}

/// The divider between headers and lanes: drag to set the header width (200 to 420, saved).
struct HeaderDivider: View {
    @Bindable var model: DocumentModel
    @State private var start: Double?
    @State private var hover = false

    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(hover || start != nil ? 0.25 : 0.001))
            .frame(width: hover || start != nil ? 2 : 8)
            .frame(width: 8)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { h in hover = h }
            // The system sets and restores the resize cursor; no push/pop stack to unbalance (T-57).
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 1).onChanged { g in
                if start == nil { start = model.timeline.headerColumnWidth }
                let r = TimelineViewModel.headerWidthRange
                model.timeline.headerWidth = min(max((start ?? 300) + Double(g.translation.width), r.lowerBound), r.upperBound)
            }.onEnded { _ in start = nil })
            .help("Drag to resize the track headers")
            .accessibilityElement()
            .accessibilityLabel("Track header width")
            .accessibilityValue(Text("\(Int(model.timeline.headerColumnWidth)) points"))
            .accessibilityAdjustableAction { dir in
                let r = TimelineViewModel.headerWidthRange
                model.timeline.headerWidth = min(max(model.timeline.headerWidth + (dir == .increment ? 16 : -16), r.lowerBound), r.upperBound)
            }
    }
}

/// A 16 pt fade at the bottom of the lanes when there is more below.
private struct BottomFade: View {
    @Bindable var model: DocumentModel
    var body: some View {
        let tl = model.timeline
        let more = tl.verticalScroll + tl.visibleHeight < tl.contentHeight - 4 && tl.contentHeight > tl.visibleHeight + 4
        LinearGradient(colors: [.clear, Noir.lane], startPoint: .top, endPoint: .bottom)
            .frame(height: 16)
            .opacity(more ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The horizontal overlay scroller: a white 25% capsule for the visible part of the project.
struct HorizontalOverlayScroller: View {
    @Bindable var model: DocumentModel
    @State private var dragStart: Double?
    @State private var hover = false

    var body: some View {
        let tl = model.timeline
        let total = max(model.project.duration, tl.scrollTime + tl.visibleDuration, 0.001)
        let showing = tl.visibleDuration < total * 0.995 || tl.scrollTime > 0.001
        GeometryReader { geo in
            let w = geo.size.width
            let thumbW = max(CGFloat(tl.visibleDuration / total) * w, 24)
            let x = CGFloat(tl.scrollTime / total) * (w - thumbW) / max(1 - CGFloat(tl.visibleDuration / total), 0.0001)
            Capsule().fill(Color.white.opacity(hover || dragStart != nil ? 0.4 : 0.25))
                .frame(width: thumbW, height: hover || dragStart != nil ? 7 : 5)
                .position(x: min(max(x, 0), w - thumbW) + thumbW / 2, y: geo.size.height / 2)
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    if dragStart == nil { dragStart = tl.scrollTime }
                    let span = total - tl.visibleDuration
                    let dt = Double(g.translation.width / max(w - thumbW, 1)) * span
                    tl.scrollTime = min(max((dragStart ?? 0) + dt, 0), max(span, 0))
                }.onEnded { _ in dragStart = nil })
        }
        .frame(height: 12)
        .onHover { hover = $0 }
        .opacity(showing ? 1 : 0)
        .allowsHitTesting(showing)
        .accessibilityElement()
        .accessibilityLabel("Horizontal scroll")
        .accessibilityValue(Text(String(format: "%.0f percent", tl.scrollTime / max(total - tl.visibleDuration, 0.001) * 100)))
        .accessibilityAdjustableAction { dir in tl.scroll(byPoints: (dir == .increment ? 1 : -1) * tl.visibleWidth / 4) }
    }
}

/// The zoom controls: −, a slider from "whole project fits" to sample level whatever the project's length
/// (T-42), +, Fit. Every zoom control anchors at the playhead when it is in view, else the centre.
struct ZoomTray: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let tl = model.timeline
        let range = Self.range(model)
        HStack(spacing: 2) {
            CommandKey(id: "view.zoomOut", model: model) { _ in Image(systemName: "minus") }
                .buttonStyle(NoirTrayKeyStyle(width: 24))
                .accessibilityIdentifier("timeline.zoomOut")
            NoirSlider("Zoom", value: Binding(get: { Self.position(tl.pointsPerSecond, range: range) },
                                              set: { v in zoom(to: Self.pointsPerSecond(v, range: range)) }), in: 0...1, showsFill: false)
                .frame(width: 96)
                .help("Zoom: left fits the whole project, right shows single samples. Pinch or ⌘-scroll also zoom.")
            CommandKey(id: "view.zoomIn", model: model) { _ in Image(systemName: "plus") }
                .buttonStyle(NoirTrayKeyStyle(width: 24))
                .accessibilityIdentifier("timeline.zoomIn")
            CommandKey(id: "view.fitWidth", model: model) { _ in Text("Fit").font(Noir.label(10.5)) }
                .buttonStyle(NoirTrayKeyStyle())
                .accessibilityIdentifier("timeline.fit")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Zoom")
    }

    /// From the zoom that fits the project to one point per sample.
    static func range(_ model: DocumentModel) -> ClosedRange<Double> {
        let fit = max(model.timeline.visibleWidth / max(model.project.duration * 1.06, 0.5), TimelineViewModel.minPointsPerSecond)
        let sample = max(model.project.sampleRate, fit * 2)
        return fit...sample
    }

    /// Slider position (0...1) on a log scale over `range`.
    static func position(_ pps: Double, range: ClosedRange<Double>) -> Double {
        let lo = log(range.lowerBound), hi = log(range.upperBound)
        return min(max((log(max(pps, 1e-6)) - lo) / max(hi - lo, 1e-9), 0), 1)
    }

    static func pointsPerSecond(_ position: Double, range: ClosedRange<Double>) -> Double {
        exp(log(range.lowerBound) + position * (log(range.upperBound) - log(range.lowerBound)))
    }

    private func zoom(to pps: Double) {
        let tl = model.timeline
        tl.zoom(by: pps / max(tl.pointsPerSecond, 1e-6), anchorX: model.zoomAnchorX)
    }
}

/// A designed empty state for a project with no tracks: three ways to start, one lit key.
struct EmptyProjectView: View {
    @Bindable var model: DocumentModel
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform.badge.plus").font(.system(size: 28, weight: .light)).foregroundStyle(Noir.ink2)
            Text("Start with some audio").font(Noir.sheetTitleFont).foregroundStyle(Noir.ink)
            Text("Drop an audio file here, or choose how to begin.").font(.body).foregroundStyle(Noir.ink2)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button { model.showImportPanel(kind: .audio) } label: { Label("Add Audio", systemImage: "plus") }
                    .buttonStyle(.noirProminent)
                Button { model.recordNow() } label: { Label("Record", systemImage: "record.circle") }
                    .buttonStyle(.noir)
                    .disabled(model.recordDisabledReason != nil)
                    .help(model.recordDisabledReason ?? "Record into a new track")
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Noir.tray.opacity(0.96))
        .overlay(RoundedRectangle(cornerRadius: Noir.radiusCard).strokeBorder(dropTargeted ? Noir.ink : .clear, style: StrokeStyle(lineWidth: 2, dash: [6, 4])))
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            model.importFiles(urls, at: 0, intoSelectedTrack: false)
            return true
        } isTargeted: { dropTargeted = $0 }
        .accessibilityIdentifier("timeline.gettingStarted")
    }
}
