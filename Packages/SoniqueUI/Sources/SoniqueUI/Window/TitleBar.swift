import AppKit
import SoniqueCore
import SwiftUI

/// The control bar (48 pt, also the window's drag area). Left: room for the traffic lights, then the project's
/// name and state. Middle: the transport and its display. Right: Undo, Redo, the recording input, Search, Save
/// (only until the project has a file) and Export.
struct TitleBar: View {
    @Bindable var model: DocumentModel
    let compact: Bool
    /// Room for the microphone's name beside its icon.
    var wide = false
    /// False while the expanded console is open: it has its own transport.
    var showsTransport = true
    @State private var isFullScreen = false

    var body: some View {
        TitleBarLayout {
            HStack(spacing: 12) {
                Color.clear.frame(width: isFullScreen ? 0 : 66, height: 1)
                HStack(spacing: 8) {
                    TitleBlock(model: model, compact: compact)
                    ProjectMenuKey()
                }
            }
            Group {
                if showsTransport {
                    TransportCluster(model: model, compact: compact)
                } else {
                    Color.clear.frame(width: 1, height: 1)
                }
            }
            HStack(spacing: compact ? 2 : 4) {
                UndoRedoKeys(model: model)
                InputKey(model: model, showsName: wide)
                CommandKey(id: "tools.commandPalette", model: model) { _ in Image(systemName: "magnifyingglass") }
                    .buttonStyle(NoirIconKeyStyle(isPlain: true))
                    .accessibilityLabel(CommandRegistry.title("tools.commandPalette"))
                    .accessibilityIdentifier("title.search")
                if model.fileURL == nil {
                    CommandKey(id: "file.saveAs", model: model) { _ in Text(CommandRegistry.title("file.save") + "…") }
                        .buttonStyle(NoirKeyStyle(size: compact ? .small : .regular))
                        .accessibilityIdentifier("title.save")
                        .padding(.leading, 4)
                }
                Group {
                    if compact {
                        CommandKey(id: "file.exportAudio", model: model) { _ in Image(systemName: "square.and.arrow.up") }
                            .buttonStyle(NoirIconKeyStyle(isPlain: true))
                    } else {
                        CommandKey(id: "file.exportAudio", model: model) { _ in Label("Export", systemImage: "square.and.arrow.up") }
                            .buttonStyle(.noir)
                            .padding(.leading, 4)
                    }
                }
                .accessibilityIdentifier("title.export")
                .coachTarget(.export, in: model)
            }
        }
        .padding(.horizontal, ConsoleMetrics.gutter)
        .frame(height: ConsoleMetrics.titleBarHeight)
        .background(Noir.body.gesture(WindowDragGesture()))
        .overlay(alignment: .bottom) { Rectangle().fill(Noir.seam).frame(height: 1) }
        .background(FullScreenReader(isFullScreen: $isFullScreen))
        .environment(\.noirSurface, .body)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Title bar")
    }
}

/// Places the left group at the left, the right group at the right and the middle one centred in the
/// window when there is room, otherwise centred in the space between.
struct TitleBarLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? subviews.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width }, height: proposal.height ?? ConsoleMetrics.titleBarHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let right = subviews[2].sizeThatFits(.unspecified)
        let middle = subviews[1].sizeThatFits(.unspecified)
        let leftIdeal = subviews[0].sizeThatFits(.unspecified)
        let gap: CGFloat = 12
        // The left group (with the title) gives way first.
        let leftW = min(leftIdeal.width, max(bounds.width - right.width - middle.width - 2 * gap, 0))
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: leftW, height: bounds.height))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
        let freeMin = bounds.minX + leftW + gap, freeMax = bounds.maxX - right.width - gap
        var x = bounds.midX - middle.width / 2
        if x < freeMin || x + middle.width > freeMax { x = (freeMin + freeMax) / 2 - middle.width / 2 }
        subviews[1].place(at: CGPoint(x: max(x, freeMin), y: bounds.midY), anchor: .leading, proposal: .unspecified)
    }
}

/// Undo and Redo, named in the tooltip with the step they act on. Right-click opens the History panel.
struct UndoRedoKeys: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let undo = model.store.undoName.map { "\(CommandRegistry.title("edit.undo")) \($0)" } ?? CommandRegistry.title("edit.undo")
        let redo = model.store.redoName.map { "\(CommandRegistry.title("edit.redo")) \($0)" } ?? CommandRegistry.title("edit.redo")
        HStack(spacing: 2) {
            key("arrow.uturn.backward.circle", undo, id: "edit.undo", identifier: "title.undo")
            key("arrow.uturn.forward.circle", redo, id: "edit.redo", identifier: "title.redo")
        }
        .contextMenu {
            Button(CommandRegistry.title("view.panel.history")) { model.panels.show(.history) }
        }
    }

    /// Right-click shows History; there is no press-and-hold (C-22).
    private func key(_ glyph: String, _ title: String, id: CommandID, identifier: String) -> some View {
        CommandKey(id: id, model: model) { _ in Image(systemName: glyph).font(.system(size: 16, weight: .regular)) }
            .buttonStyle(NoirIconKeyStyle(isPlain: true))
            .help(CommandPresentation(id, document: model).map { $0.isEnabled ? ConsoleShortcuts.help(title, id) : ($0.reason ?? title) } ?? title)
            .accessibilityLabel(title)
            .accessibilityIdentifier(identifier)
    }
}

/// The project name over "Edited", "Not saved" or the folder. Click the name to rename; ⌘-click shows
/// the folders it lives in.
struct TitleBlock: View {
    @Bindable var model: DocumentModel
    let compact: Bool
    @State private var draft = ""
    @FocusState private var editing: Bool

    private var status: String {
        if model.fileURL == nil { return "Not saved" }
        return model.isEdited ? "Edited" : "Saved"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.isRenaming {
                TextField("Project name", text: $draft)
                    .textFieldStyle(.plain).font(.body.weight(.semibold)).foregroundStyle(Noir.ink)
                    .focused($editing)
                    .onAppear { draft = model.displayName; editing = true }
                    .onSubmit { model.finishRename(draft) }
                    .onExitCommand { model.isRenaming = false }
                    .onChange(of: editing) { _, now in if !now && model.isRenaming { model.finishRename(draft) } }
            } else {
                Text(model.displayName).font(.system(size: 14, weight: .semibold)).foregroundStyle(Noir.ink).lineLimit(1).truncationMode(.tail)
            }
            if !compact {
                Text(status).font(Noir.detailFont).foregroundStyle(Noir.ink2).lineLimit(1).truncationMode(.tail)
            }
        }
        .frame(minWidth: 40, maxWidth: 260, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) { showPathMenu() } else { model.beginRename() }
        }
        .help(model.fileURL == nil ? "Click to save and name the project" : "Click to rename; ⌘-click for the folders it is in")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(model.displayName), \(status)"))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(model.fileURL == nil ? "Saves and names the project" : "Renames the project")
        .accessibilityAction { model.beginRename() }
        .accessibilityIdentifier("title.name")
    }

    private func showPathMenu() {
        guard var url = model.fileURL else { return }
        let menu = NSMenu()
        while url.pathComponents.count > 1 {
            let target = url
            let item = NSMenuItem(title: FileManager.default.displayName(atPath: url.path), action: nil, keyEquivalent: "")
            item.image = NSWorkspace.shared.icon(forFile: url.path)
            item.image?.size = NSSize(width: 16, height: 16)
            item.representedObject = target
            item.target = PathMenuTarget.shared
            item.action = #selector(PathMenuTarget.reveal(_:))
            menu.addItem(item)
            url.deleteLastPathComponent()
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

/// The round chevron beside the project's name: save, duplicate, show in Finder, versions and tags.
struct ProjectMenuKey: View {
    static var nodes: [MenuNode] {
        MainMenuBuilder.ids(["file.save", "file.saveAs", "file.duplicateProject", "-", "file.revealInFinder", "file.browseVersions", "-", "file.metadata"])
    }

    var body: some View {
        CommandMenuButton(title: "Project", nodes: { Self.nodes }) {
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Noir.ink2)
                .frame(width: 17, height: 17).background(Circle().fill(Noir.roundKey))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .fixedSize()
        .help("Project menu")
        .accessibilityLabel("Project")
        .accessibilityIdentifier("title.projectMenu")
    }
}

@MainActor
final class PathMenuTarget: NSObject {
    static let shared = PathMenuTarget()
    @objc func reveal(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// The recording input: a microphone, with the device's name when there is room; opens Audio Setup.
/// A `warn` dot shows when there is no input.
struct InputKey: View {
    @Bindable var model: DocumentModel
    let showsName: Bool

    private var deviceName: String { model.engine.currentInputDevice?.name ?? "No input" }
    private var unavailable: Bool { model.recordDisabledReason != nil }

    /// Two or three words for why recording can't happen ("No Microphone", "Mic Access Off").
    static func shortReason(_ reason: String) -> String {
        let r = reason.lowercased()
        if r.contains("permission") || r.contains("access") || r.contains("allow") { return "Mic Access Off" }
        if r.contains("no audio input") || r.contains("no input") || r.contains("connect") { return "No Microphone" }
        return "Input Unavailable"
    }

    var body: some View {
        Button { model.engine.refreshDevices(); model.showAudioSetup.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: unavailable ? "mic.slash" : "mic").font(.system(size: 14))
                    .overlay(alignment: .topTrailing) {
                        if unavailable { Circle().fill(Noir.warn).frame(width: 6, height: 6).offset(x: 4, y: -2) }
                    }
                if showsName {
                    Text(unavailable ? (model.recordDisabledReason.map(Self.shortReason) ?? "No Input") : deviceName)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 150)
                }
            }
        }
        .buttonStyle(InputKeyStyle(showsName: showsName))
        .fixedSize()
        .popover(isPresented: $model.showAudioSetup, arrowEdge: .bottom) { AudioSetupPopover(model: model) }
        .help(unavailable ? (model.recordDisabledReason ?? "No input device") : "Recording input: \(deviceName). Click to change.")
        .accessibilityLabel("Recording input")
        .accessibilityValue(Text(unavailable ? "Unavailable, \(model.recordDisabledReason ?? "")" : deviceName))
        .accessibilityIdentifier("title.input")
    }
}

/// A plain bar icon, or the icon with a name beside it.
private struct InputKeyStyle: ButtonStyle {
    let showsName: Bool
    @State private var hover = false
    @Environment(\.isFocused) private var isFocused
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Noir.label(12))
            .foregroundStyle(Noir.ink)
            .padding(.horizontal, showsName ? 8 : 0)
            .frame(minWidth: Noir.heightRegular)
            .frame(height: Noir.heightRegular)
            .background(Noir.keyShape.fill(configuration.isPressed ? Noir.keyPressed : (hover ? Noir.roundKeyHover : .clear)))
            .contentShape(Noir.keyShape)
            .noirFocusRing(Noir.keyShape, isFocused: isFocused)
            .onHover { hover = $0 }
    }
}

/// Reports whether the window is in full screen (the traffic lights are hidden there).
struct FullScreenReader: NSViewRepresentable {
    @Binding var isFullScreen: Bool

    func makeNSView(context: Context) -> ReaderView {
        let v = ReaderView()
        v.onChange = { full in if isFullScreen != full { isFullScreen = full } }
        return v
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        var onChange: ((Bool) -> Void)?
        private var tokens: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tokens.forEach { NotificationCenter.default.removeObserver($0) }
            tokens = []
            guard let window else { return }
            onChange?(window.styleMask.contains(.fullScreen))
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                tokens.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let w = self.window else { return }
                        self.onChange?(w.styleMask.contains(.fullScreen))
                    }
                })
            }
        }
    }
}
