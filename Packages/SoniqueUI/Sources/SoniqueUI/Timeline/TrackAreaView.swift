import AppKit
import SoniqueCore
import SoniqueRender
import SwiftUI

/// A view that never takes mouse events (content layers stacked over the lanes).
final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { true }
}

/// Flipped document view of the vertical scroll view.
final class TrackDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// The track stack: SwiftUI headers + Metal lanes + interaction + overlay, with native
/// vertical scrolling and virtual (model-driven) horizontal scrolling.
@MainActor
final class TrackAreaView: NSView {
    let model: DocumentModel
    let scrollView = NSScrollView()
    let documentView = TrackDocumentView()
    let headerHost: NSHostingView<HeaderColumnView>
    let laneView: LaneInteractionView
    let contentContainer = PassthroughView()
    let metalView = TimelineMetalView(frame: .zero)
    let overlay: CanvasOverlayView
    /// The add-track row and the spare grid under the last track.
    let tailHost: NSHostingView<TrackTailView>
    private(set) var layoutInfo = TrackLayout(project: Project())
    private var observing = false
    private var pendingRefresh = false

    init(model: DocumentModel) {
        self.model = model
        headerHost = NSHostingView(rootView: HeaderColumnView(model: model, heights: [:]))
        headerHost.sizingOptions = []
        laneView = LaneInteractionView(model: model)
        overlay = CanvasOverlayView(model: model)
        tailHost = NSHostingView(rootView: TrackTailView(model: model))
        tailHost.sizingOptions = []
        super.init(frame: .zero)
        laneView.area = self
        overlay.area = self
        wantsLayer = true

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.verticalScroller = NoirScroller()
        scrollView.drawsBackground = false
        scrollView.verticalScrollElasticity = .allowed
        scrollView.horizontalScrollElasticity = .none
        scrollView.documentView = documentView
        scrollView.contentView.postsBoundsChangedNotifications = true
        documentView.addSubview(headerHost)
        documentView.addSubview(laneView)
        addSubview(scrollView)
        contentContainer.addSubview(metalView)
        contentContainer.addSubview(overlay)
        addSubview(contentContainer)
        // Above the Metal lanes so the add row and the spare grid show across the whole width.
        addSubview(tailHost)
        NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        RenderPipelines.warmUp()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    var headerWidth: CGFloat { CGFloat(model.timeline.headerColumnWidth) }
    var verticalOffset: CGFloat { scrollView.contentView.bounds.origin.y }
    var laneWidth: CGFloat { max(bounds.width - headerWidth - (scrollView.verticalScroller?.frame.width ?? 0) * (scrollView.verticalScroller?.isHidden == false ? 1 : 0), 10) }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        layoutDocument()
        let lanesRect = NSRect(x: headerWidth, y: 0, width: laneWidth, height: bounds.height)
        contentContainer.frame = lanesRect
        metalView.frame = contentContainer.bounds
        overlay.frame = contentContainer.bounds
        let tl = model.timeline
        if abs(tl.visibleWidth - Double(laneWidth)) > 0.5 { tl.visibleWidth = Double(laneWidth) }
        if abs(tl.visibleHeight - Double(bounds.height)) > 0.5 { tl.visibleHeight = Double(bounds.height) }
        scheduleRefresh()
    }

    private func layoutDocument() {
        let contentH = scrollView.contentSize.height
        let docH = max(layoutInfo.totalHeight + TrackLayout.addRowHeight + 48, contentH)
        let w = scrollView.contentSize.width
        if documentView.frame.size != NSSize(width: w, height: docH) {
            documentView.frame = NSRect(x: 0, y: 0, width: w, height: docH)
        }
        headerHost.frame = NSRect(x: 0, y: 0, width: headerWidth, height: layoutInfo.totalHeight)
        laneView.frame = NSRect(x: headerWidth, y: 0, width: max(w - headerWidth, 10), height: docH)
        layoutTail()
        if abs(model.timeline.contentHeight - Double(docH)) > 0.5 { model.timeline.contentHeight = Double(docH) }
    }

    /// The add row follows the bottom of the last track as the stack scrolls.
    private func layoutTail() {
        let docH = documentView.frame.height
        let y = layoutInfo.totalHeight - verticalOffset
        tailHost.frame = NSRect(x: 0, y: y, width: scrollView.contentSize.width, height: max(docH - layoutInfo.totalHeight, TrackLayout.addRowHeight))
    }

    @objc private func clipBoundsChanged() {
        model.timeline.verticalScroll = Double(verticalOffset)
        layoutTail()
        scheduleRefresh()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        scheduleRefresh()
    }

    /// Scrolls vertically so `trackID` is visible.
    func reveal(track id: TrackID) {
        guard let l = layoutInfo.lane(for: id) else { return }
        let visible = scrollView.contentView.bounds
        if l.y < visible.minY || l.maxY > visible.maxY {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(0, l.y - 20)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    // MARK: Observation-driven refresh

    func scheduleRefresh() {
        guard !pendingRefresh else { return }
        pendingRefresh = true
        Task { @MainActor [weak self] in
            self?.pendingRefresh = false
            self?.refresh()
        }
    }

    /// Rebuilds the Metal scene and overlay; re-arms observation of everything read.
    func refresh() {
        withObservationTracking {
            let newLayout = TrackLayout(project: model.project, fill: bounds.height)
            if newLayout != layoutInfo {
                layoutInfo = newLayout
                needsLayout = true
                let heights = Dictionary(uniqueKeysWithValues: newLayout.lanes.map { ($0.trackID, Double($0.height)) })
                headerHost.rootView = HeaderColumnView(model: model, heights: heights)
                Task { @MainActor [weak self] in
                    if self?.model.timeline.laneHeights != heights { self?.model.timeline.laneHeights = heights }
                }
            }
            metalView.scene = SceneBuilder.build(model: model, layout: layoutInfo, width: Double(laneWidth), height: Double(bounds.height), verticalOffset: verticalOffset, appearance: effectiveAppearance)
            overlay.captureState()
            _ = model.timeline.headerColumnWidth
            _ = model.timeline.redrawToken
        } onChange: { [weak self] in
            Task { @MainActor in self?.scheduleRefresh() }
        }
        overlay.needsDisplay = true
    }
}

/// SwiftUI column of track headers, sized to match lane heights exactly.
struct HeaderColumnView: View {
    @Bindable var model: DocumentModel
    /// Lane heights from the track area's layout (auto heights included).
    let heights: [TrackID: Double]

    private func height(_ t: Track) -> CGFloat { heights[t.id].map { CGFloat($0) } ?? TrackLayout.height(of: t) }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(model.project.tracks) { t in
                HeaderSlot(model: model, track: t, height: height(t))
                    .id(t.id)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Bridges the AppKit track area into SwiftUI.
struct TrackAreaRepresentable: NSViewRepresentable {
    let model: DocumentModel

    func makeNSView(context: Context) -> TrackAreaView {
        let v = TrackAreaView(model: model)
        model.trackArea = v
        return v
    }

    func updateNSView(_ nsView: TrackAreaView, context: Context) {
        nsView.scheduleRefresh()
    }
}

/// One header with its gestures: drag the card up or down to reorder tracks (T-23) and drag the bottom 8 pt to
/// resize the track; double-click that edge for automatic heights (T-22).
struct HeaderSlot: View {
    @Bindable var model: DocumentModel
    let track: Track
    let height: CGFloat
    @State private var dropTargeted = false
    @State private var resizeStart: Double?

    var body: some View {
        TrackHeaderView(model: model, track: track, isSelected: model.selection.trackIDs.contains(track.id), height: height)
            .frame(height: height)
            .draggable(track.id.uuidString) {
                Text(track.name).font(.body.weight(.semibold)).padding(8).background(Noir.keyShape.fill(Noir.card))
            }
            .dropDestination(for: String.self) { items, _ in
                guard let raw = items.first, let id = UUID(uuidString: raw), id != track.id else { return false }
                model.moveTrack(id, before: track.id)
                return true
            } isTargeted: { dropTargeted = $0 }
            .overlay(alignment: .top) {
                // The insertion line while a header is dragged over this one.
                if dropTargeted { Capsule().fill(Noir.ink).frame(height: 2).padding(.horizontal, 6).accessibilityHidden(true) }
            }
            .overlay(alignment: .bottom) {
                Color.clear
                    .frame(height: 8)
                    .contentShape(Rectangle())
                    .pointerStyle(.rowResize)
                    .gesture(DragGesture(minimumDistance: 4).onChanged { g in
                        if resizeStart == nil { resizeStart = Double(height); model.freezeAutoTrackHeights() }
                        let h = max(40, min(800, (resizeStart ?? 128) + Double(g.translation.height)))
                        model.setTrackFlag(track.id) { $0.height = h; $0.isCollapsed = false }
                    }.onEnded { _ in resizeStart = nil })
                    .onTapGesture(count: 2) { model.restoreAutoTrackHeights() }
                    .help("Drag to resize the track; double-click for automatic height")
                    .accessibilityHidden(true)
            }
    }
}

