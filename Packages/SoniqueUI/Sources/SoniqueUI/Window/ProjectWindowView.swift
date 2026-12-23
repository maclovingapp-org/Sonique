import SoniqueCore
import SwiftUI

/// Root SwiftUI view of a project window: the control bar, the toolbar, the workspace (timeline and panels) and
/// the bottom bar, or the expanded console in its place. Every size comes from `ConsoleMetrics`, so the content always fits the window (880×600 and up).
public struct ProjectWindowView: View {
    @Bindable var model: DocumentModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var windowHeight: CGFloat = 760
    @State private var expandedConsole: Bool

    public init(model: DocumentModel) { self.init(model: model, expandedConsole: false) }

    /// `expandedConsole` starts with the console open (screenshots).
    init(model: DocumentModel, expandedConsole: Bool) {
        self.model = model
        _expandedConsole = State(initialValue: expandedConsole)
    }

    public var body: some View {
        GeometryReader { geo in
            let m = ConsoleMetrics(windowSize: geo.size, compactConsole: !expandedConsole)
            VStack(spacing: 0) {
                TitleBar(model: model, compact: m.widthClass == .xs, wide: m.widthClass >= .m, showsTransport: !expandedConsole)
                WorkflowBar(model: model, compact: m.widthClass == .xs)
                    .overlay(alignment: .bottom) { Rectangle().fill(Noir.seam).frame(height: 1) }
                WorkspaceView(model: model, m: m, collapseConsole: expandedConsole ? { expandedConsole = false } : nil)
                    .frame(height: max(m.workspaceHeight, 0))
                if expandedConsole {
                    ConsoleView(model: model, m: m)
                        .padding(.horizontal, ConsoleMetrics.gutter)
                        .padding(.top, ConsoleMetrics.U.topGap * m.s)
                        .frame(height: m.consoleHeight, alignment: .top)
                        .background(Noir.body)
                        .overlay(alignment: .top) { Rectangle().fill(Noir.seam).frame(height: ConsoleMetrics.blockGap) }
                } else {
                    BottomBar(model: model, compact: m.widthClass == .xs, expand: { expandedConsole = true })
                        .padding(.top, ConsoleMetrics.blockGap)
                        .background(Noir.seam)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            .overlay(alignment: .bottom) { MessageOverlay(model: model).padding(.bottom, m.consoleHeight + 8) }
            .onAppear { model.timeline.compactHeaders = m.widthClass == .xs }
            .onChange(of: m.widthClass) { _, c in model.timeline.compactHeaders = c == .xs }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { windowHeight = $0 }
        .noirWindowBackground()
        .noirScreen()
        .ignoresSafeArea(edges: .top)
        .overlay { FloatingPanels(model: model) }
        .overlay(alignment: .topTrailing) { QuickStartCoach(model: model).padding(.top, 70).padding(.trailing, 24) }
        .sheet(item: $model.sheet) { sheet in
            DocumentSheetHost(model: model, sheet: sheet)
                .environment(\.noirSheetMaxHeight, max(windowHeight - 120, 320))
                .noirScreen()
                .presentationBackground(Noir.sheet)
        }
        .animation(Motion.adaptive(reduceMotion, Motion.panel), value: model.panels.animationKey)
        .focusedSceneValue(\.documentModel, model)
    }
}

/// The timeline tray with the panel docks around it. The side dock is resizable (280 to 420, 480 in L and
/// XL) and the bottom dock too (180 to 360); both sizes are saved with the project. Where there is no room
/// (XS windows for side panels; for bottom panels, when the dock would get under 180 pt) a panel opens as
/// a drawer over the timeline instead: one drawer at a time, and Esc or a click in the timeline hides it,
/// keeping its tabs (P-02, P-06, P-07). The timeline never gets less than 200 pt.
struct WorkspaceView: View {
    @Bindable var model: DocumentModel
    let m: ConsoleMetrics
    var collapseConsole: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sideRange: ClosedRange<CGFloat> { 280...m.sidePanelMaxWidth }
    private var bottomRange: ClosedRange<CGFloat> {
        let maxH = max(m.bottomDockMaxHeight, ConsoleMetrics.bottomDockMinHeight)
        return ConsoleMetrics.bottomDockMinHeight...maxH
    }

    /// The docks this window size turns into drawers.
    static func drawerDocks(_ m: ConsoleMetrics) -> Set<PanelDock> {
        var d = Set<PanelDock>()
        if m.sidePanelsAsDrawer { d.insert(.trailing) }
        if m.bottomPanelsAsDrawer { d.insert(.bottom) }
        return d
    }

    var body: some View {
        let drawers = Self.drawerDocks(m)
        let layout = model.panels
        let trailing = !layout.trailingPanels.isEmpty
        let bottom = !layout.bottomPanels.isEmpty
        let sideDrawer = drawers.contains(.trailing)
        let bottomDrawer = drawers.contains(.bottom)
        let sideW = clamp(CGFloat(layout.trailingWidth), sideRange)
        let bottomH = clamp(CGFloat(layout.bottomHeight), bottomRange)
        let bottomOpen = bottomDrawer && bottom && !layout.collapsed.contains(.bottom)
        let sideOpen = sideDrawer && trailing && !layout.collapsed.contains(.trailing) && !bottomOpen
        VStack(spacing: ConsoleMetrics.blockGap) {
            HStack(spacing: 0) {
                TimelineTray(model: model, showsStatus: collapseConsole == nil, collapseConsole: collapseConsole)
                    .overlay(alignment: .top) { BannerStack(model: model) }
                if trailing && !sideDrawer {
                    DockDivider(axis: .vertical, value: Binding(get: { CGFloat(model.panels.trailingWidth) },
                                                                set: { model.panels.trailingWidth = Double(clamp($0, sideRange)) }), range: sideRange, inverted: true)
                    dock(.trailing).frame(width: sideW)
                }
            }
            if bottom && !bottomDrawer {
                VStack(spacing: 0) {
                    // No divider when there is nothing to resize (P-02).
                    if bottomRange.upperBound > bottomRange.lowerBound {
                        DockDivider(axis: .horizontal, value: Binding(get: { CGFloat(model.panels.bottomHeight) },
                                                                      set: { model.panels.bottomHeight = Double(clamp($0, bottomRange)) }), range: bottomRange, inverted: true)
                            .padding(.top, -ConsoleMetrics.blockGap)
                            .zIndex(1)
                    }
                    dock(.bottom).frame(height: bottomH)
                }
            }
        }
        .overlay(alignment: .trailing) {
            if sideOpen {
                dock(.trailing, drawer: true)
                    .frame(width: 320)
                    .compositingGroup()
                    .shadow(color: .black.opacity(0.6), radius: 20, x: -6)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottom) {
            if bottomOpen {
                dock(.bottom, drawer: true)
                    .frame(height: m.bottomDrawerHeight)
                    .compositingGroup()
                    .shadow(color: .black.opacity(0.6), radius: 20, y: -6)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(Noir.seam)
        .onAppear { syncDrawers(drawers) }
        .onChange(of: drawers) { _, d in syncDrawers(d) }
    }

    /// Tells the layout which docks are drawers; going back to docked shows every hidden drawer again.
    private func syncDrawers(_ d: Set<PanelDock>) {
        guard model.panels.drawerDocks != d else { return }
        model.panels.drawerDocks = d
        model.panels.collapsed = model.panels.collapsed.intersection(d)
        // Both docks became drawers: keep only one open.
        if d.count == 2, !model.panels.collapsed.contains(.trailing), !model.panels.collapsed.contains(.bottom),
           !model.panels.trailingPanels.isEmpty, !model.panels.bottomPanels.isEmpty {
            model.panels.collapsed.insert(.trailing)
        }
    }

    private func dock(_ d: PanelDock, drawer: Bool = false) -> some View {
        PanelDockView(model: model, dock: d, isDrawer: drawer)
            .background(Noir.tray)
            .clipped()
    }

    private func clamp(_ v: CGFloat, _ r: ClosedRange<CGFloat>) -> CGFloat { min(max(v, r.lowerBound), r.upperBound) }
}

/// The black seam between the timeline and a dock, draggable to resize the dock.
struct DockDivider: View {
    enum Axis { case vertical, horizontal }
    let axis: Axis
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>
    /// The dock is after the divider, so dragging toward it makes it smaller.
    let inverted: Bool
    static let target: CGFloat = 11
    @State private var start: CGFloat?
    @State private var hover = false

    var body: some View {
        let active = hover || start != nil
        ZStack {
            Color.clear
            Capsule().fill(Color.white.opacity(active ? 0.6 : 0.28))
                .frame(width: axis == .vertical ? 2 : 36, height: axis == .vertical ? 36 : 2)
        }
        // An 11 pt target around the 3 pt seam.
        .frame(width: axis == .vertical ? Self.target : nil, height: axis == .horizontal ? Self.target : nil)
        .contentShape(Rectangle())
        .onHover { h in hover = h }
        .pointerStyle(axis == .vertical ? .columnResize : .rowResize)
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { g in
            if start == nil { start = value }
            let d = axis == .vertical ? g.translation.width : g.translation.height
            value = min(max((start ?? value) + (inverted ? -d : d), range.lowerBound), range.upperBound)
        }.onEnded { _ in start = nil })
        .padding(axis == .vertical ? .horizontal : .vertical, -(Self.target - ConsoleMetrics.blockGap) / 2)
        .zIndex(1)
        .accessibilityElement()
        .accessibilityLabel(axis == .vertical ? "Panel width" : "Panel height")
        .accessibilityValue(Text("\(Int(value)) points"))
        .accessibilityAdjustableAction { dir in
            value = min(max(value + (dir == .increment ? 20 : -20), range.lowerBound), range.upperBound)
        }
    }
}

/// The progress HUD (glass capsule, bottom centre) with a Cancel that cancels the whole job.
struct MessageOverlay: View {
    @Bindable var model: DocumentModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            if let hud = model.hud {
                ProgressHUD(state: hud)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(Motion.adaptive(reduceMotion), value: model.hud?.id)
    }

}

struct ProgressHUD: View {
    @Bindable var state: ProgressHUDState

    var body: some View {
        HStack(spacing: 12) {
            NoirProgressRing(fraction: state.fraction)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.title).font(.body.weight(.semibold)).foregroundStyle(Noir.ink)
                if let d = state.detail { Text(d).font(Noir.detailFont).foregroundStyle(Noir.ink2) }
            }
            if let f = state.fraction {
                Text(f.formatted(.percent.precision(.fractionLength(0)))).font(Noir.label(11)).foregroundStyle(Noir.ink2)
            }
            if let cancel = state.cancel {
                Button("Cancel", action: cancel).buttonStyle(.noirCompact)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .noirFloatingSurface(Capsule())
        .accessibilityElement(children: .combine)
    }
}

extension FocusedValues {
    @Entry public var documentModel: DocumentModel?
}
