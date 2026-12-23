import AppKit

/// A keyboard shortcut, stored as a portable string like `"cmd+shift+k"` or `"space"`.
public struct Shortcut: Hashable, Codable, Sendable, CustomStringConvertible {
    public var key: String
    public var command: Bool
    public var shift: Bool
    public var option: Bool
    public var control: Bool

    public init(_ key: String, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.key = key.lowercased()
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    /// Parses `"cmd+opt+shift+ctrl+x"` (any order).
    public init?(parsing text: String) {
        let parts = text.lowercased().split(separator: "+").map(String.init)
        guard let k = parts.last, !k.isEmpty else { return nil }
        self.init(k, command: parts.contains("cmd"), shift: parts.contains("shift"), option: parts.contains("opt"), control: parts.contains("ctrl"))
    }

    public var storageString: String {
        var p = [String]()
        if control { p.append("ctrl") }
        if option { p.append("opt") }
        if shift { p.append("shift") }
        if command { p.append("cmd") }
        p.append(key)
        return p.joined(separator: "+")
    }

    public var description: String { displayString }

    static let specialKeys: [String: (equivalent: String, glyph: String)] = [
        "space": (" ", "Space"),
        "delete": ("\u{8}", "⌫"),
        "forwarddelete": ("\u{7F}", "⌦"),
        "return": ("\r", "↩"),
        "escape": ("\u{1B}", "⎋"),
        "tab": ("\t", "⇥"),
        "left": (String(UnicodeScalar(NSLeftArrowFunctionKey).map(Character.init) ?? " "), "←"),
        "right": (String(UnicodeScalar(NSRightArrowFunctionKey).map(Character.init) ?? " "), "→"),
        "up": (String(UnicodeScalar(NSUpArrowFunctionKey).map(Character.init) ?? " "), "↑"),
        "down": (String(UnicodeScalar(NSDownArrowFunctionKey).map(Character.init) ?? " "), "↓"),
        "home": (String(UnicodeScalar(NSHomeFunctionKey).map(Character.init) ?? " "), "Fn←"),
        "end": (String(UnicodeScalar(NSEndFunctionKey).map(Character.init) ?? " "), "Fn→"),
        "pageup": (String(UnicodeScalar(NSPageUpFunctionKey).map(Character.init) ?? " "), "⇞"),
        "pagedown": (String(UnicodeScalar(NSPageDownFunctionKey).map(Character.init) ?? " "), "⇟"),
    ]

    /// Key equivalent string for NSMenuItem.
    public var menuKeyEquivalent: String {
        if let s = Shortcut.specialKeys[key] { return s.equivalent }
        if key.count > 1, key.hasPrefix("f"), let n = Int(key.dropFirst()), (1...20).contains(n),
           let scalar = UnicodeScalar(NSF1FunctionKey + n - 1) {
            return String(Character(scalar))
        }
        return key
    }

    public var modifierFlags: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if command { f.insert(.command) }
        if shift { f.insert(.shift) }
        if option { f.insert(.option) }
        if control { f.insert(.control) }
        return f
    }

    /// Characters shown for keys that read better as what they type: ⌘+ and ⌘− for zoom.
    static let displayKeys: [String: String] = ["=": "+", "-": "−"]
    /// Shifted punctuation is shown as the character it types (⇧, shows as <), the same as the menu bar.
    static let shiftedDisplay: [String: String] = [
        ",": "<", ".": ">", "/": "?", ";": ":", "'": "\"", "[": "{", "]": "}", "\\": "|",
        "=": "+", "-": "_", "`": "~",
    ]

    /// "⌃⌥⇧⌘K" style. One function for menus, tooltips, Help and Settings (C-29).
    public var displayString: String {
        var s = ""
        if control { s += "⌃" }
        if option { s += "⌥" }
        if shift && Shortcut.shiftedDisplay[key] == nil { s += "⇧" }
        if command { s += "⌘" }
        if let sp = Shortcut.specialKeys[key] { return s + sp.glyph }
        if shift, let shown = Shortcut.shiftedDisplay[key] { return s + shown }
        if let shown = Shortcut.displayKeys[key] { return s + shown }
        return s + key.uppercased()
    }

    /// True for single keys without ⌘/⌃/⌥ that would collide with typing.
    public var isBareKey: Bool { !command && !control && !option }

    /// Keys a text field uses for editing (arrows, delete, space, return), with or without ⇧/⌥/⌘. While
    /// the person types in a field these never run a command.
    public var isTextEditingKey: Bool {
        guard !control else { return false }
        return ["left", "right", "up", "down", "delete", "forwarddelete", "space", "return", "home", "end", "tab"].contains(key)
    }

    /// Builds a shortcut from a key event (for the shortcut recorder and canvas key handling).
    public init?(event: NSEvent) {
        guard let chars = event.charactersIgnoringModifiers?.lowercased(), let first = chars.unicodeScalars.first else { return nil }
        var key: String
        switch Int(first.value) {
        case NSLeftArrowFunctionKey: key = "left"
        case NSRightArrowFunctionKey: key = "right"
        case NSUpArrowFunctionKey: key = "up"
        case NSDownArrowFunctionKey: key = "down"
        case NSHomeFunctionKey: key = "home"
        case NSEndFunctionKey: key = "end"
        case NSPageUpFunctionKey: key = "pageup"
        case NSPageDownFunctionKey: key = "pagedown"
        case 0x20: key = "space"
        case 0x08, 0x7F: key = event.keyCode == 117 ? "forwarddelete" : "delete"
        case 0x0D, 0x03: key = "return"
        case 0x1B: key = "escape"
        case 0x09: key = "tab"
        case NSF1FunctionKey...(NSF1FunctionKey + 19): key = "f\(Int(first.value) - NSF1FunctionKey + 1)"
        default: key = chars
        }
        let f = event.modifierFlags
        // Shifted punctuation arrives as the base key with shift.
        self.init(key, command: f.contains(.command), shift: f.contains(.shift), option: f.contains(.option), control: f.contains(.control))
    }
}
