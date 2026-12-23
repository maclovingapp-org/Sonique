import AppKit

extension Shortcut {
    private static let shiftedPunctuation: [String: String] = [
        ",": "<", ".": ">", "/": "?", ";": ":", "'": "\"", "[": "{", "]": "}", "\\": "|",
        "=": "+", "-": "_", "`": "~", "1": "!", "2": "@", "3": "#", "4": "$", "5": "%",
        "6": "^", "7": "&", "8": "*", "9": "(", "0": ")",
    ]

    /// Key equivalent + modifier mask as NSMenuItem expects (shifted punctuation folded).
    public var menuEquivalent: (key: String, modifiers: NSEvent.ModifierFlags) {
        var mods = modifierFlags
        var k = menuKeyEquivalent
        if shift, let s = Shortcut.shiftedPunctuation[key] {
            k = s
            mods.remove(.shift)
        }
        return (k, mods)
    }
}

/// Target of every Sonique menu item. Resolves the command, validates it against the current
/// document, and forwards standard editing actions to text fields while the user is typing.
@MainActor
public final class MenuDispatcher: NSObject, NSMenuItemValidation, NSMenuDelegate {
    public static let shared = MenuDispatcher()

    /// Builders for menus whose contents change (recents, effects, macros, workspaces).
    var dynamicBuilders: [ObjectIdentifier: (NSMenu) -> Void] = [:]

    /// Standard text actions used when a text field is first responder.
    private static let textActions: [String: Selector] = [
        "edit.cut": #selector(NSText.cut(_:)), "edit.copy": #selector(NSText.copy(_:)),
        "edit.paste": #selector(NSText.paste(_:)), "edit.delete": #selector(NSText.delete(_:)),
        "select.all": #selector(NSText.selectAll(_:)),
        "edit.undo": Selector(("undo:")), "edit.redo": Selector(("redo:")),
    ]

    static var isEditingText: Bool {
        guard let r = NSApp.keyWindow?.firstResponder else { return false }
        return r is NSText || r is NSTextField
    }

    public func item(for id: CommandID, title: String? = nil) -> NSMenuItem {
        let reg = CommandRegistry.shared
        let cmd = reg.command(id)
        let item = NSMenuItem(title: title ?? cmd?.title ?? id.rawValue, action: #selector(performCommand(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = id.rawValue
        if let s = reg.shortcut(for: id) {
            let eq = s.menuEquivalent
            item.keyEquivalent = eq.key
            item.keyEquivalentModifierMask = eq.modifiers
        }
        if let img = cmd?.systemImage {
            item.image = NSImage(systemSymbolName: img, accessibilityDescription: nil)
        }
        if let h = cmd?.help, !h.isEmpty { item.toolTip = h }
        return item
    }

    @objc public func performCommand(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        if MenuDispatcher.isEditingText, let sel = MenuDispatcher.textActions[raw] {
            NSApp.sendAction(sel, to: nil, from: sender)
            return
        }
        AppController.shared.run(CommandID(raw))
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let raw = item.representedObject as? String else { return true }
        let id = CommandID(raw)
        if MenuDispatcher.isEditingText {
            if MenuDispatcher.textActions[raw] != nil { return true }
            if let s = CommandRegistry.shared.shortcut(for: id), s.isBareKey || s.isTextEditingKey { return false }
        }
        guard let cmd = CommandRegistry.shared.command(id) else { return false }
        let ctx = AppController.shared.context()
        if let checked = cmd.isChecked { item.state = checked(ctx) ? .on : .off }
        if raw == "edit.undo" { item.title = ctx.document?.store.undoName.map { "Undo \($0)" } ?? "Undo" }
        if raw == "edit.redo" { item.title = ctx.document?.store.redoName.map { "Redo \($0)" } ?? "Redo" }
        let a = cmd.availability(ctx)
        item.toolTip = a.isEnabled ? (cmd.help.isEmpty ? nil : cmd.help) : a.reason
        return a.isEnabled
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        dynamicBuilders[ObjectIdentifier(menu)]?(menu)
    }

    /// Registers a menu whose items are rebuilt each time it opens.
    public func makeDynamic(_ menu: NSMenu, _ builder: @escaping (NSMenu) -> Void) {
        menu.delegate = self
        dynamicBuilders[ObjectIdentifier(menu)] = builder
    }
}
