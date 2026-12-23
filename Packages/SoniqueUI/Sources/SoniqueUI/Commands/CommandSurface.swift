import AppKit
import SwiftUI

/// What every surface (bars, deck keys, context menus, Search, tooltips) shows for a registered command.
/// The title, shortcut, enablement and reason all come from the registry (UX rebuild §1.7, C-08, C-31).
@MainActor
public struct CommandPresentation: Equatable {
    public let id: CommandID
    public let title: String
    /// The deck key's name ("Trim").
    public let shortTitle: String
    public let shortcut: String?
    public let isEnabled: Bool
    public let reason: String?
    public let isChecked: Bool

    public init?(_ id: CommandID, document: DocumentModel?) {
        guard let cmd = CommandRegistry.shared.command(id) else { return nil }
        let ctx = AppController.shared.context(for: document)
        let a = cmd.availability(ctx)
        self.id = id
        title = cmd.title
        shortTitle = cmd.shortTitle
        shortcut = CommandRegistry.shared.shortcut(for: id)?.displayString
        isEnabled = a.isEnabled
        reason = a.reason
        isChecked = cmd.isChecked?(ctx) ?? false
    }

    /// "Split (⌘B)" when it can run; otherwise the reason it can't.
    public var tooltip: String {
        if !isEnabled, let reason { return reason }
        return shortcut.map { "\(title) (\($0))" } ?? title
    }

    /// The status-line words for the control under the pointer: "Split · ⌘B", or the reason.
    public var statusText: String {
        if !isEnabled, let reason { return reason }
        return shortcut.map { "\(title) · \($0)" } ?? title
    }
}

/// A key that runs a registered command: title, tooltip, status line, enablement from the registry.
struct CommandKey<Label: View>: View {
    let id: CommandID
    @Bindable var model: DocumentModel
    @ViewBuilder var label: (CommandPresentation) -> Label

    var body: some View {
        let p = CommandPresentation(id, document: model)
        Button { AppController.shared.run(id, document: model) } label: {
            if let p { label(p) }
        }
        .disabled(!(p?.isEnabled ?? false))
        .help(p?.tooltip ?? "")
        .consoleHint(p?.statusText ?? "", model.hints)
        .accessibilityLabel(p?.title ?? "")
        .accessibilityHint(p?.isEnabled == false ? (p?.reason ?? "") : "")
    }
}

/// A button that opens an AppKit menu built from registry nodes, so menu rows show the registry's titles,
/// shortcuts and disabled state exactly as the menu bar does. SwiftUI draws and sizes the label; a clear AppKit
/// view over it takes the click and is the accessibility element.
struct CommandMenuButton<Label: View>: View {
    var title: String = ""
    let nodes: () -> [MenuNode]
    @ViewBuilder var label: () -> Label

    var body: some View {
        label()
            .accessibilityHidden(true)
            .overlay { MenuButtonArea(title: title, nodes: nodes) }
    }
}

private struct MenuButtonArea: NSViewRepresentable {
    let title: String
    let nodes: () -> [MenuNode]

    func makeNSView(context: Context) -> MenuButtonView {
        let v = MenuButtonView(nodes: nodes)
        v.setAccessibilityLabel(title)
        return v
    }

    func updateNSView(_ view: MenuButtonView, context: Context) {
        view.nodes = nodes
        view.setAccessibilityLabel(title)
    }
}

/// Pops the menu up under itself on click.
final class MenuButtonView: NSView {
    var nodes: () -> [MenuNode]

    init(nodes: @escaping () -> [MenuNode]) {
        self.nodes = nodes
        super.init(frame: .zero)
        setAccessibilityRole(.menuButton)
        setAccessibilityElement(true)
    }

    /// A plain NSView reports itself as disabled to VoiceOver; this menu button is always usable.
    override func isAccessibilityEnabled() -> Bool { true }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func mouseDown(with event: NSEvent) { popUp() }
    override func accessibilityPerformPress() -> Bool { popUp(); return true }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        MainMenuBuilder.build(nodes(), into: menu)
        return menu
    }

    func popUp() {
        makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
    }
}

extension NSMenuItem {
    /// An AppKit context-menu row for a registered command: registry title, shortcut and availability.
    @MainActor
    static func command(_ id: CommandID, document: DocumentModel?, title: String? = nil) -> NSMenuItem {
        let item = MenuDispatcher.shared.item(for: id, title: title)
        if let p = CommandPresentation(id, document: document) {
            item.isEnabled = p.isEnabled
            item.state = p.isChecked ? .on : .off
            if !p.isEnabled { item.toolTip = p.reason }
        }
        return item
    }
}
