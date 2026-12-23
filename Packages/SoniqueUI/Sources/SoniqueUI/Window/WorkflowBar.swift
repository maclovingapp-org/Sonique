import SoniqueCore
import SwiftUI

/// The toolbar (40 pt) under the control bar. Left: the three editing modes, Clips, Range and Split. Middle:
/// Edit ▾, Effects and Add Marker. Right: the selection's exact Start and End, Snap ▾ and More ▾. Names,
/// shortcuts and disabled reasons come from the command registry; the status line under the lanes has the
/// guidance.
struct WorkflowBar: View {
    @Bindable var model: DocumentModel
    /// Below 1040 pt only the mode in use and the menus keep their words.
    var compact = false

    var body: some View {
        TitleBarLayout {
            EditModeTray(model: model, compact: compact)
            editTray
            HStack(spacing: compact ? 8 : 14) {
                SelectionFields(model: model, compact: compact)
                SnapMenu(model: model)
                CommandMenuButton(title: "More", nodes: { WorkflowMenus.more }) {
                    Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundStyle(Noir.ink)
                        .frame(width: Noir.heightRegular, height: Noir.heightRegular).contentShape(Rectangle())
                }
                .fixedSize()
                .help("More panels and tools")
                .accessibilityLabel("More")
                .accessibilityIdentifier("workflow.more")
            }
        }
        .padding(.horizontal, ConsoleMetrics.gutter)
        .frame(height: ConsoleMetrics.workflowBarHeight)
        .background(Noir.tray)
        .environment(\.noirSurface, .tray)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Editing actions")
    }

    private var editTray: some View {
        NoirKeyTray(spacing: 2) {
            CommandMenuButton(title: "Edit", nodes: { WorkflowMenus.edit }) {
                HStack(spacing: 6) {
                    Text("Edit").font(Noir.label(12))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Noir.ink2)
                }
                .foregroundStyle(Noir.ink)
                .padding(.horizontal, 10).frame(height: 24).contentShape(Rectangle())
            }
            .fixedSize()
            .help("Edit the selection")
            .accessibilityLabel("Edit")
            .accessibilityIdentifier("workflow.edit")
            .coachTarget(.edit, .fade, in: model)
            Button { model.showEffectPicker = true } label: { BarLabel("Effects", systemImage: "wand.and.stars", showsTitle: !compact) }
                .buttonStyle(NoirTrayKeyStyle(height: 24, isOn: model.showEffectPicker))
                .disabled(!model.hasAudioContent || model.blocksEditing)
                .help(model.editingBlockedReason ?? (model.hasAudioContent ? "Choose an effect for the selection" : "Add some audio first"))
                .consoleHint(model.editingBlockedReason ?? "Effects · choose an effect for the selection", model.hints)
                .popover(isPresented: $model.showEffectPicker, arrowEdge: .bottom) { EffectPicker(model: model) { model.showEffectPicker = false } }
                .accessibilityLabel("Effects")
                .accessibilityIdentifier("workflow.effects")
            CommandKey(id: "edit.addLabelAtPlayback", model: model) { p in BarLabel(p.title, systemImage: "flag", showsTitle: !compact) }
                .buttonStyle(NoirTrayKeyStyle(height: 24))
                .accessibilityIdentifier("workflow.addMarker")
        }
    }
}

/// An icon, with its name beside it when there is room.
struct BarLabel: View {
    let title: String
    let systemImage: String
    let showsTitle: Bool
    init(_ title: String, systemImage: String, showsTitle: Bool) {
        self.title = title
        self.systemImage = systemImage
        self.showsTitle = showsTitle
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage).font(.system(size: 13, weight: .medium))
            if showsTitle { Text(title).font(Noir.label(12)).lineLimit(1) }
        }
    }
}

/// Clips, Range and Split: what a press in the lanes does. The mode in use is raised and always named.
struct EditModeTray: View {
    @Bindable var model: DocumentModel
    let compact: Bool

    var body: some View {
        let tl = model.timeline
        let selecting = tl.tool == .selection
        NoirKeyTray(spacing: 2) {
            key("Clips", icon: "cursorarrow", isOn: selecting && tl.moveClipsByDefault, id: "timeline.mode.clips",
                help: "Drag clips to move them between tracks. Drag their edges to trim.") {
                tl.moveClipsByDefault = true
                tl.tool = .selection
            }
            key("Range", icon: "selection.pin.in.out", isOn: selecting && !tl.moveClipsByDefault, id: "timeline.mode.range",
                help: "Drag over the waveform to select audio. Command-drag moves a clip.") {
                tl.moveClipsByDefault = false
                tl.tool = .selection
            }
            .coachTarget(.range, in: model)
            key("Split", icon: "scissors", isOn: tl.tool == .split, id: "timeline.tool.split",
                help: "Click a clip to split it. Escape returns to editing.") {
                tl.tool = tl.tool == .split ? .selection : .split
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Timeline editing tools")
    }

    private func key(_ title: String, icon: String, isOn: Bool, id: String, help: String, action: @escaping () -> Void) -> some View {
        Button { action(); model.focusLanes() } label: { BarLabel(title, systemImage: icon, showsTitle: isOn || !compact) }
            .buttonStyle(NoirTrayKeyStyle(height: 24, isOn: isOn))
            .help(help)
            .consoleHint(help, model.hints)
            .accessibilityLabel(id == "timeline.tool.split" ? "Split tool" : title)
            .accessibilityValue(isOn ? "Selected" : "Not selected")
            .accessibilityIdentifier(id)
    }
}

/// The selection's exact start and end. Type a time and press Return to change it.
struct SelectionFields: View {
    @Bindable var model: DocumentModel
    let compact: Bool
    @State private var start = ""
    @State private var end = ""

    var body: some View {
        HStack(spacing: compact ? 6 : 10) {
            field("Start", text: $start, isStart: true)
            field("End", text: $end, isStart: false)
        }
        .onAppear { refresh() }
        .onChange(of: model.selection) { _, _ in refresh() }
        .onChange(of: model.timeline.timeFormat) { _, _ in refresh() }
    }

    private func field(_ label: String, text: Binding<String>, isStart: Bool) -> some View {
        HStack(spacing: 6) {
            Text(label).font(Noir.label(11, .regular)).foregroundStyle(Noir.ink2)
            TextField(label, text: text)
                .textFieldStyle(.plain)
                .font(Noir.label(12, .regular))
                .foregroundStyle(Noir.ink)
                .frame(width: compact ? 82 : 92)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(Noir.keyShape.fill(Noir.fieldRaised))
                .onSubmit { commit(isStart: isStart) }
                .onExitCommand { refresh(); model.focusLanes() }
                .accessibilityLabel("Timeline selection \(label.lowercased())")
        }
        .fixedSize()
    }

    private func refresh() {
        start = model.timeline.timeFormat.format(model.selection.start, context: model.timeContext)
        end = model.timeline.timeFormat.format(model.selection.end, context: model.timeContext)
    }

    private func commit(isStart: Bool) {
        guard let value = MainTime.parse(isStart ? start : end, format: model.timeline.timeFormat, context: model.timeContext) else {
            model.toast("Enter a time such as 1:23.4 or 83.4", style: .warning)
            refresh()
            return
        }
        model.select { _, selection in
            selection.clipIDs = []
            selection.labelIDs = []
            selection.setRange(isStart ? value : selection.start, isStart ? selection.end : value)
        }
        model.timeline.moveClipsByDefault = false
        model.timeline.tool = .selection
        refresh()
        model.focusLanes()
    }
}

/// Snap ▾: the word over the choice in use, with the same menu as View ▸ Snap (C-19).
struct SnapMenu: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let snap = model.timeline.snap
        CommandMenuButton(title: "Snap: \(snap.menuTitle)", nodes: { MainMenuBuilder.snapNodes() }) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Snap").font(Noir.label(10, .regular)).foregroundStyle(Noir.ink2)
                HStack(spacing: 4) {
                    Text(snap.menuTitle).font(Noir.label(12)).foregroundStyle(Noir.ink).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(Noir.ink2)
                }
            }
            .frame(minWidth: 40, alignment: .leading)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .fixedSize()
        .help("Snap: \(snap.menuTitle). Choose what edits snap to.")
        .accessibilityIdentifier("timeline.snap")
    }
}

/// The toolbar's menus, as registry nodes (C-16).
@MainActor
enum WorkflowMenus {
    static var edit: [MenuNode] {
        MainMenuBuilder.ids(["select.all", "select.none", "-", "edit.cut", "edit.copy", "edit.paste", "edit.duplicate", "-",
                             "edit.split", "edit.join", "edit.trim", "-", "edit.delete"]) + [
            .submenu("Delete Options", MainMenuBuilder.ids(["edit.silence", "edit.splitDelete", "edit.rippleDelete"])),
            .separator,
        ] + MainMenuBuilder.ids(["fx.sonique.fadeIn", "fx.sonique.fadeOut", "fx.sonique.amplify", "fx.sonique.normalize"])
    }

    static var more: [MenuNode] {
        MainMenuBuilder.ids(["view.panel.labels", "view.panel.loudness", "view.panel.history", "-", "tracks.transcribe", "-"]) + [
            .submenu("Advanced", PanelKind.advanced.map { .command(CommandID("view.panel.\($0.rawValue)")) }),
        ]
    }
}
