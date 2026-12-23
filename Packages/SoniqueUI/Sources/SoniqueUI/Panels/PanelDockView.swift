import SwiftUI

/// Hosts the panels docked to one edge: the `PanelHeader` over the panel in front.
struct PanelDockView: View {
    @Bindable var model: DocumentModel
    let dock: PanelDock
    var isDrawer = false

    private var panels: [PanelKind] { model.panels.panels(in: dock) }
    private var front: PanelKind {
        let s = dock == .trailing ? model.panels.trailingSelection : model.panels.bottomSelection
        return panels.contains(s) ? s : (panels.first ?? s)
    }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(model: model, panel: front, siblings: panels, dock: dock, closeSize: isDrawer ? 28 : 24)
            Rectangle().fill(Noir.line).frame(height: 1)
            PanelContent(model: model, panel: front)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
        }
        .environment(\.noirSurface, .tray)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("\(front.title) panel"))
    }
}

/// One header for every panel (P-05, P-55): the panel's name (a switcher when its dock holds several),
/// at most one primary action, a ⋯ menu, and ✕. The name gives way first, so ✕ is never pushed out.
struct PanelHeader: View {
    @Bindable var model: DocumentModel
    let panel: PanelKind
    let siblings: [PanelKind]
    let dock: PanelDock
    var closeSize: CGFloat = 24

    /// Height of the header, and the content padding every panel uses.
    static let height: CGFloat = 36
    static let padding: CGFloat = 12

    var body: some View {
        HStack(spacing: 6) {
            switcher.layoutPriority(-1)
            Spacer(minLength: 4)
            PanelHeaderActions(model: model, panel: panel)
            Button { model.panels.visible.remove(panel) } label: { Image(systemName: "xmark") }
                .buttonStyle(NoirTrayKeyStyle(width: closeSize, height: closeSize))
                .help("Close \(panel.title)")
                .accessibilityLabel("Close \(panel.title)")
        }
        .padding(.leading, PanelHeader.padding)
        .padding(.trailing, 6)
        .frame(height: Self.height)
    }

    private var title: some View {
        Text(panel.title).font(.body.weight(.semibold)).foregroundStyle(Noir.ink).lineLimit(1).truncationMode(.tail)
    }

    @ViewBuilder private var switcher: some View {
        let moves = panel.canMove ? PanelDock.allCases.filter { $0 != dock } : []
        if siblings.count <= 1 && moves.isEmpty {
            title.accessibilityAddTraits(.isHeader)
        } else {
            Menu {
                if siblings.count > 1 {
                    ForEach(siblings) { p in
                        Toggle(p.title, isOn: Binding(get: { p == panel }, set: { _ in model.panels.show(p) }))
                    }
                }
                if !moves.isEmpty {
                    if siblings.count > 1 { NoirMenuSeparator() }
                    ForEach(moves, id: \.self) { d in Button(d.moveTitle) { model.panels.move(panel, to: d) } }
                }
            } label: {
                HStack(spacing: 4) {
                    title
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Noir.ink2)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .help(siblings.count > 1 ? "Show another open panel" : "Move \(panel.title)")
            .accessibilityLabel(Text("\(panel.title), \(siblings.count) open panels"))
        }
    }
}

/// Each panel's primary action and ⋯ menu, for its header.
struct PanelHeaderActions: View {
    @Bindable var model: DocumentModel
    let panel: PanelKind

    var body: some View {
        switch panel {
        case .effectsRack:
            let target = model.currentRackTarget
            AddEffectMenu(model: model, target: target)
            NoirMoreMenu("More for Track Effects") {
                if case .track = target {
                    Button("Copy Effects to Selected Tracks") { model.copyRackChain(from: target, to: model.selectedTrackIDs) }
                        .disabled(model.selectedTrackIDs.subtracting([target.trackID].compactMap { $0 }).isEmpty || model.rackEffects(target).isEmpty)
                    Button("Copy Effects to All Tracks") { model.copyRackChain(from: target, to: Set(model.project.audioTracks.map(\.id))) }
                        .disabled(model.rackEffects(target).isEmpty)
                    NoirMenuSeparator()
                }
                Button(CommandRegistry.title("fx.managePlugins")) { AppController.shared.run("fx.managePlugins", document: model) }
            }
        case .labels:
            Button(CommandRegistry.title("edit.addLabelAtPlayback")) { model.addMarker() }
                .buttonStyle(.noirCompact)
                .disabled(model.blocksEditing)
                .help(ConsoleShortcuts.help("Add a marker at the playhead, or over the time selection", "edit.addLabelAtPlayback"))
            NoirMoreMenu("More for Markers") {
                Button(CommandRegistry.title("file.importLabels")) { AppController.shared.run("file.importLabels", document: model) }
                Button(CommandRegistry.title("file.exportLabels")) { AppController.shared.run("file.exportLabels", document: model) }
                    .disabled(!model.project.tracks.contains { $0.kind == .label && !$0.labels.isEmpty })
            }
        case .history:
            NoirMoreMenu("More for History") {
                Toggle("Show Step Sizes", isOn: Bindable(model.panelState).showStepSizes)
                NoirMenuSeparator()
                Button("Clear Undo History…") { model.clearUndoHistory() }
                    .disabled(!(model.store.canUndo || model.store.canRedo))
            }
        case .mixer:
            // Strips with dead meters need a word (P-56).
            if !model.project.audioTracks.isEmpty, !model.project.audioTracks.contains(where: { !$0.clips.isEmpty }) {
                Text("No audio yet. Record or add audio to mix it here.").font(Noir.detailFont).foregroundStyle(Noir.ink2).lineLimit(1)
            }
        case .loudness:
            NoirMoreMenu("More for Loudness") {
                Button("Restart Live Measurement") { model.engine.resetLoudness() }
            }
        default:
            EmptyView()
        }
    }
}

/// Floating (undocked) advanced panels: r20 floating surfaces, draggable by their header, kept inside the
/// window, resizable from the corner (at least 280×200). Frames are saved in the layout.
struct FloatingPanels: View {
    @Bindable var model: DocumentModel

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(Array(model.panels.floatingPanels.enumerated()), id: \.element) { i, p in
                    FloatingPanel(model: model, panel: p, bounds: geo.size, index: i)
                }
            }
        }
        .allowsHitTesting(!model.panels.floatingPanels.isEmpty)
    }
}

struct FloatingPanel: View {
    @Bindable var model: DocumentModel
    let panel: PanelKind
    let bounds: CGSize
    let index: Int
    @State private var dragStart: CGRect?

    static let minSize = CGSize(width: 280, height: 200)

    private var frame: CGRect {
        let stored = model.panels.floatingFrames[panel] ?? CGRect(x: bounds.width - 360 - CGFloat(index) * 24, y: 90 + CGFloat(index) * 24, width: 340, height: 280)
        return Self.clamp(stored, in: bounds)
    }

    /// Keeps a panel inside the window and at least the minimum size.
    static func clamp(_ r: CGRect, in bounds: CGSize) -> CGRect {
        let w = min(max(r.width, minSize.width), max(bounds.width - 16, minSize.width))
        let h = min(max(r.height, minSize.height), max(bounds.height - 16, minSize.height))
        let x = min(max(r.minX, 8), max(bounds.width - w - 8, 8))
        let y = min(max(r.minY, 8), max(bounds.height - h - 8, 8))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    var body: some View {
        let f = frame
        VStack(spacing: 0) {
            PanelHeader(model: model, panel: panel, siblings: [panel], dock: .floating)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { g in
                if dragStart == nil { dragStart = f }
                guard let s = dragStart else { return }
                model.panels.floatingFrames[panel] = Self.clamp(s.offsetBy(dx: g.translation.width, dy: g.translation.height), in: bounds)
            }.onEnded { _ in dragStart = nil })
            Rectangle().fill(Noir.line).frame(height: 1)
            PanelContent(model: model, panel: panel)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
        }
        .frame(width: f.width, height: f.height)
        .noirFloatingSurface(RoundedRectangle(cornerRadius: Noir.radiusSheet, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Noir.radiusSheet, style: .continuous))
        .overlay(alignment: .bottomTrailing) { resizeHandle(f) }
        .position(x: f.midX, y: f.midY)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("\(panel.title) panel"))
    }

    private func resizeHandle(_ f: CGRect) -> some View {
        Image(systemName: "arrow.down.right")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(Noir.ink2)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { g in
                if dragStart == nil { dragStart = f }
                guard let s = dragStart else { return }
                model.panels.floatingFrames[panel] = Self.clamp(CGRect(x: s.minX, y: s.minY, width: s.width + g.translation.width, height: s.height + g.translation.height), in: bounds)
            }.onEnded { _ in dragStart = nil })
            .help("Drag to resize")
            .accessibilityHidden(true)
    }
}
