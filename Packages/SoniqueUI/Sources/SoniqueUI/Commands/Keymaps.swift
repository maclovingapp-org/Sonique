import Foundation

/// A named set of default shortcuts. Users customise on top of the active keymap.
public struct Keymap: Sendable {
    public let id: String
    public let name: String
    public let shortcuts: [CommandID: Shortcut]
    /// Extra shortcuts for commands that have two (installed as hidden menu items).
    public let alternates: [(CommandID, Shortcut)]

    init(id: String, name: String, shortcuts: [CommandID: Shortcut], alternates: [(String, String)] = []) {
        self.id = id
        self.name = name
        self.shortcuts = shortcuts
        self.alternates = alternates.compactMap { pair in Shortcut(parsing: pair.1).map { (CommandID(pair.0), $0) } }
    }

    public static let all: [Keymap] = [.sonique, .audacity]

    /// The keymap for new installs (UX rebuild §1.4, §1.7).
    public static let defaultID = "sonique"

    /// "macNative" was the 1.1.1 name of the Sonique keymap; settings saved with it keep working.
    public static func named(_ id: String) -> Keymap {
        if id == "macNative" { return .sonique }
        return all.first { $0.id == id } ?? .sonique
    }

    private static func map(_ pairs: [(String, String)]) -> [CommandID: Shortcut] {
        var d = [CommandID: Shortcut]()
        for (id, s) in pairs { if let sc = Shortcut(parsing: s) { d[CommandID(id)] = sc } }
        return d
    }

    /// Standard macOS shortcuts both keymaps share.
    private static let mac: [(String, String)] = [
        ("file.new", "cmd+n"), ("file.open", "cmd+o"), ("file.close", "cmd+w"), ("file.save", "cmd+s"),
        ("file.saveAs", "cmd+shift+s"), ("file.home", "cmd+shift+h"), ("file.importAudio", "cmd+shift+i"),
        ("file.exportAudio", "cmd+shift+e"),
        ("edit.undo", "cmd+z"), ("edit.redo", "cmd+shift+z"), ("edit.cut", "cmd+x"), ("edit.copy", "cmd+c"),
        ("edit.paste", "cmd+v"), ("edit.delete", "delete"), ("edit.duplicate", "cmd+d"),
        ("select.all", "cmd+a"), ("select.none", "cmd+shift+a"),
        ("tools.commandPalette", "cmd+shift+p"), ("app.settings", "cmd+,"),
        ("transport.playStop", "space"), ("transport.record", "r"), ("transport.recordNewTrack", "shift+r"),
        ("nav.left", "left"), ("nav.right", "right"), ("nav.shiftLeft", "shift+left"), ("nav.shiftRight", "shift+right"),
        ("nav.up", "up"), ("nav.down", "down"),
    ]

    /// The "Sonique" keymap. Without modifiers only Space, Return, R, M, ⌫, the arrows and Esc (UX rebuild §1.7).
    public static let sonique = Keymap(id: "sonique", name: "Sonique", shortcuts: map(mac + [
        ("transport.playSelection", "shift+space"), ("transport.stopGoBack", "opt+space"),
        ("transport.skipStart", "return"), ("transport.skipEnd", "cmd+right"),
        ("transport.loop", "cmd+l"),
        ("select.prevLabel", "opt+left"), ("select.nextLabel", "opt+right"),
        ("edit.split", "cmd+b"), ("edit.join", "cmd+j"), ("edit.trim", "cmd+t"),
        ("edit.silence", "shift+delete"), ("edit.splitDelete", "opt+delete"), ("edit.rippleDelete", "ctrl+delete"),
        ("edit.addLabelAtPlayback", "m"),
        ("view.zoomIn", "cmd+="), ("view.zoomOut", "cmd+-"), ("view.fitWidth", "cmd+0"), ("view.zoomSelection", "cmd+opt+0"),
        ("edit.nudgeLeft", "cmd+opt+left"), ("edit.nudgeRight", "cmd+opt+right"),
        ("select.prevClipBoundary", "opt+,"), ("select.nextClipBoundary", "opt+."),
        ("tracks.addMono", "cmd+shift+n"), ("view.fitHeight", "cmd+shift+f"), ("fx.repeatLast", "cmd+r"),
        ("view.panel.mixer", "cmd+opt+1"), ("view.panel.effectsRack", "cmd+opt+2"), ("view.panel.inspector", "cmd+opt+3"),
        ("view.panel.labels", "cmd+opt+4"), ("transport.audioSetup", "cmd+opt+a"),
        ("window.minimize", "cmd+m"),
    ]), alternates: [("transport.skipStart", "cmd+left"), ("tools.commandPalette", "cmd+f")])

    /// "Audacity Compatible": Audacity's shortcuts, for people who come from it.
    public static let audacity = Keymap(id: "audacity", name: "Audacity Compatible", shortcuts: map(mac + [
        ("file.exportMultiple", "cmd+shift+l"),
        ("edit.splitCut", "cmd+opt+x"), ("edit.splitDelete", "cmd+opt+k"), ("edit.silence", "cmd+l"),
        ("edit.trim", "cmd+t"), ("edit.rippleDelete", "ctrl+delete"), ("edit.insertPreserveSync", "ctrl+shift+v"),
        ("edit.join", "cmd+j"), ("edit.detachAtSilences", "cmd+opt+j"), ("edit.pasteTextToLabel", "cmd+opt+v"),
        ("edit.split", "cmd+i"), ("edit.splitNew", "cmd+opt+i"), ("edit.addLabel", "cmd+b"), ("edit.addLabelAtPlayback", "cmd+m"),
        ("select.allTracks", "cmd+shift+k"), ("select.syncGroup", "cmd+shift+y"),
        ("view.zoomIn", "cmd+1"), ("view.zoomNormal", "cmd+2"), ("view.zoomOut", "cmd+3"),
        ("view.zoomSelection", "cmd+e"), ("view.fitWidth", "cmd+f"), ("view.fitHeight", "cmd+shift+f"),
        ("view.zoomToggle", "shift+z"), ("view.collapseAll", "ctrl+shift+c"), ("view.expandAll", "ctrl+shift+x"),
        ("view.panel.inspector", "ctrl+cmd+i"), ("view.panel.history", "ctrl+cmd+h"), ("view.panel.mixer", "ctrl+cmd+b"),
        ("view.panel.labels", "ctrl+cmd+l"),
        ("transport.stop", "o"), ("transport.playStopSetCursor", "x"), ("transport.pause", "p"),
        ("transport.punchAndRoll", "shift+d"), ("transport.timerRecord", "shift+t"),
        ("transport.skipStart", "home"), ("transport.skipEnd", "end"), ("transport.cutPreview", "c"), ("transport.loop", "l"),
        ("transport.scrubBackward", "u"), ("transport.scrubForward", "i"),
        ("select.cursorShortLeft", ","), ("select.cursorShortRight", "."),
        ("select.cursorLongLeft", "shift+,"), ("select.cursorLongRight", "shift+."),
        ("select.cursorToTrackStart", "j"), ("select.cursorToTrackEnd", "k"),
        ("select.trackStartToCursor", "shift+j"), ("select.cursorToTrackEndSelect", "shift+k"),
        ("select.leftAtPlayback", "["), ("select.rightAtPlayback", "]"),
        ("select.zeroCrossings", "z"), ("select.toggleSpectral", "q"),
        ("select.prevLabel", "opt+left"), ("select.nextLabel", "opt+right"),
        ("select.prevClipBoundary", "opt+,"), ("select.nextClipBoundary", "opt+."),
        ("edit.nudgeLeft", "cmd+opt+left"), ("edit.nudgeRight", "cmd+opt+right"),
        ("tracks.addMono", "cmd+shift+n"), ("tracks.muteAll", "cmd+u"), ("tracks.unmuteAll", "cmd+shift+u"),
        ("tracks.mixAndRenderNew", "cmd+shift+m"), ("tracks.effectsRack", "e"),
        ("fx.repeatLast", "cmd+r"), ("an.contrast", "ctrl+shift+t"),
        ("tools.tool.selection", "f1"), ("tools.tool.split", "s"),
        ("tools.tool.zoom", "f4"), ("tools.tool.trim", "f5"), ("tools.tool.draw", "f6"),
        ("file.metadata", "cmd+opt+m"), ("help.shortcuts", "cmd+shift+/"),
        ("window.minimize", "ctrl+cmd+m"),
    ]))
}
