import AppKit
import SoniqueCore

/// Declarative description of the menu bar.
public indirect enum MenuNode {
    case command(CommandID)
    case separator
    case submenu(String, [MenuNode])
    case dynamic(String, (NSMenu) -> Void)
    case system(String, Selector, key: String = "", modifiers: NSEvent.ModifierFlags = [.command])
}

/// Builds `NSApp.mainMenu` from `MenuNode` trees. Extra top-level menus (Transport, Generate,
/// Effect, Analyze…) are contributed by `MainMenuBuilder.contributors`.
@MainActor
public enum MainMenuBuilder {
    /// Menus contributed by other subsystems, keyed by title, inserted in `menuOrder`.
    public static var contributors: [String: () -> [MenuNode]] = [:]
    public static func install() {
        PluginsService.shared.install()
        let main = NSMenu()
        main.addItem(topLevel(appMenu(), title: "Sonique"))
        for title in menuOrder {
            let nodes = contributors[title]?() ?? builtIn(title)
            guard !nodes.isEmpty || title == "Window" || title == "Help" else { continue }
            let item = topLevel(nodes, title: title)
            if title == "Edit" { for hidden in hiddenShortcutItems() { item.submenu?.addItem(hidden) } }
            main.addItem(item)
            if title == "Window", let m = item.submenu { NSApp.windowsMenu = m }
            if title == "Help", let m = item.submenu { NSApp.helpMenu = m }
        }
        NSApp.mainMenu = main
    }

    static func topLevel(_ nodes: [MenuNode], title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        build(nodes, into: menu)
        item.submenu = menu
        return item
    }

    public static func build(_ nodes: [MenuNode], into menu: NSMenu) {
        for n in nodes {
            switch n {
            case let .command(id):
                menu.addItem(MenuDispatcher.shared.item(for: id))
            case .separator:
                if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
            case let .submenu(title, children):
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                let sub = NSMenu(title: title)
                build(children, into: sub)
                item.submenu = sub
                menu.addItem(item)
            case let .dynamic(title, builder):
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                let sub = NSMenu(title: title)
                MenuDispatcher.shared.makeDynamic(sub) { m in
                    m.removeAllItems()
                    builder(m)
                }
                builder(sub)
                item.submenu = sub
                menu.addItem(item)
            case let .system(title, sel, key, mods):
                let item = NSMenuItem(title: title, action: sel, keyEquivalent: key)
                item.keyEquivalentModifierMask = mods
                menu.addItem(item)
            }
        }
        if let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
    }

    static func appMenu() -> [MenuNode] {
        [
            .command("help.about"), .command("help.checkUpdates"), .separator,
            .command("app.settings"), .separator,
            .dynamic("Services") { m in NSApp.servicesMenu = m },
            .separator,
            .system("Hide Sonique", #selector(NSApplication.hide(_:)), key: "h"),
            .system("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h", modifiers: [.command, .option]),
            .system("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator,
            .system("Quit Sonique", #selector(NSApplication.terminate(_:)), key: "q"),
        ]
    }

    static func ids(_ raw: [String]) -> [MenuNode] { raw.map { $0 == "-" ? .separator : .command(CommandID($0)) } }

    static let menuOrder = ["File", "Edit", "View", "Playback", "Tracks", "Effects", "Window", "Help"]

    /// Where a command category sits in the menu bar (for lists grouped by menu).
    static func menuRank(_ category: String) -> Int {
        let top = category.components(separatedBy: " ▸ ").first ?? category
        return menuOrder.firstIndex(of: top) ?? (top == "Sonique" ? -1 : menuOrder.count)
    }

    static func builtIn(_ title: String) -> [MenuNode] {
        switch title {
        case "File":
            return ids(["file.new", "file.newRecord", "file.home", "file.open"]) + [
                .dynamic("Open Recent") { m in RecentOpener.populate(m) },
                .separator,
            ] + ids(["file.close", "file.save", "file.saveAs", "file.duplicateProject"]) + [
                .submenu("Revert To", ids(["file.revert", "file.browseVersions"])),
                .separator,
                .command("file.importAudio"),
                .submenu("Import", ids(["file.importLabels", "file.importAudacity", "-", "file.importRaw", "file.importSampleData"])),
                .separator,
                .command("file.exportAudio"),
                .submenu("Export", ids(["file.exportSelection", "file.exportTracks", "file.exportMultiple", "-", "file.exportLabels", "file.exportChapters"])),
                .command("file.exportAndShare"),
                .separator,
            ] + ids(["file.metadata", "file.revealInFinder", "-"]) + [
                .submenu("Automation", ids(["tools.macros"]) + [.dynamic("Apply Macro") { m in MacroMenu.populate(m) }] + ids(["-", "tools.scriptConsole", "tools.runScript"])),
                .submenu("Advanced", ids(["file.compact", "tools.screenshot"])),
            ]
        case "Edit":
            return ids(["edit.undo", "edit.redo", "-", "edit.cut", "edit.copy", "edit.paste", "edit.pasteNew", "edit.duplicate", "edit.delete"]) + [
                .submenu("Delete Options", ids(["edit.silence", "edit.splitDelete", "edit.rippleDelete", "-", "edit.splitCut", "edit.insertPreserveSync"])),
                .separator,
            ] + ids(["select.all", "select.none"]) + [
                .submenu("Select", ids(["select.allTracks", "select.syncGroup", "-", "select.leftAtPlayback", "select.rightAtPlayback",
                                        "select.trackStartToCursor", "select.cursorToTrackEndSelect", "select.trackStartToEnd", "select.clipUnderCursor", "-",
                                        "select.storeSelection", "select.retrieveSelection", "-", "select.zeroCrossings", "-",
                                        "select.toggleSpectral", "select.spectralHigherPeak", "select.spectralLowerPeak"])),
                .separator,
            ] + ids(["edit.split", "edit.join", "edit.trim"]) + [
                .submenu("Clip", ids(["edit.splitNew", "-", "edit.nudgeLeft", "edit.nudgeRight", "-", "edit.groupClips", "edit.ungroupClips",
                                      "edit.clipLock", "edit.clipBringToFront", "-", "edit.clipResetStretch", "edit.deleteClips"])),
                .submenu("Markers", ids(["edit.addLabelAtPlayback", "edit.editLabels", "edit.pasteTextToLabel", "-", "edit.typeToCreateLabel"]) + [
                    .separator,
                    .submenu("Marked Audio", Edit.LabeledAudioOperation.allCases.map { .command(CommandID("edit.labeled.\($0)")) }),
                ]),
                .submenu("Silences", ids(["edit.splitAtSilences", "edit.detachAtSilences"])),
                .separator,
                .submenu("Advanced", [.submenu("Pointer Tool", EditTool.allCases.map { .command(CommandID("tools.tool.\($0.rawValue)")) })]),
            ]
        case "View":
            return ids(["view.zoomIn", "view.zoomOut", "view.zoomSelection", "view.fitWidth", "view.fitHeight", "-", "view.collapseAll", "view.expandAll", "-"]) + [
                .submenu("Track Display", TrackViewMode.allCases.map { .command(CommandID("view.trackView.\($0.rawValue)")) }),
                .submenu("Time Format", TimeFormat.allCases.map { .command(CommandID("view.timeFormat.\($0.id)")) }),
                .submenu("Snap", snapNodes()),
                .separator,
                .submenu("Panels", PanelKind.everyday.map { .command(CommandID("view.panel.\($0.rawValue)")) } + [
                    .separator,
                    .submenu("Advanced", PanelKind.advanced.map { .command(CommandID("view.panel.\($0.rawValue)")) } + [.separator, layoutsNode()]),
                ]),
                .separator,
            ] + ids(["view.showEnvelopes", "view.pinnedPlayhead", "-"]) + [
                .system("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), key: "f", modifiers: [.command, .control]),
            ]
        case "Playback":
            return ids(["transport.playStop", "transport.playSelection", "transport.stopGoBack", "-",
                        "transport.skipStart", "transport.skipEnd", "select.prevLabel", "select.nextLabel", "-",
                        "transport.loop", "transport.setLoopToSelection", "transport.clearLoop", "-"]) + [
                .submenu("Play Around Selection", ids(["transport.cutPreview", "-", "transport.playBeforeStart", "transport.playAfterStart", "transport.playBeforeEnd", "transport.playAfterEnd", "transport.playBeforeAfterStart", "transport.playBeforeAfterEnd"])),
                .submenu("Speed", ids(["transport.playAtSpeed", "transport.playAtSpeedLooped", "transport.playAtSpeedCutPreview", "-", "transport.speedUp", "transport.speedDown"])),
                .separator,
            ] + ids(["transport.record", "transport.recordNewTrack", "transport.timerRecord"]) + [
                .submenu("Recording Options", ids(["transport.countdown", "transport.overdub", "transport.playthrough", "transport.soundActivated", "transport.metronome", "-", "transport.punchAndRoll", "transport.monitor"])),
                .separator,
                .command("transport.audioSetup"),
                .submenu("Advanced", ids(["transport.measureLatency", "transport.rescanDevices", "-", "transport.scrubBackward", "transport.scrubForward"])),
            ]
        case "Tracks":
            return [
                .submenu("Add Track", ids(["tracks.addMono", "tracks.addStereo", "tracks.addLabel"]) + [.separator, .submenu("Advanced", ids(["tracks.addTime"]))]),
            ] + ids(["tracks.duplicate", "tracks.remove", "-", "tracks.muteSelected", "tracks.soloSelected", "tracks.muteAll", "tracks.unmuteAll", "-"]) + [
                .submenu("Move", ids(["tracks.moveUp", "tracks.moveDown", "tracks.moveTop", "tracks.moveBottom", "-", "tracks.sortByTime", "tracks.sortByName"])),
                .submenu("Color", [.command("tracks.colorChoose"), .separator] + TrackColor.allCases.map { .command(CommandID("tracks.color.\($0.rawValue)")) }),
                .submenu("Combine", ids(["tracks.align.endToEnd", "tracks.mixAndRenderNew", "tracks.mixAndRender", "tracks.mixStereoToMono"])),
                .submenu("Stereo", ids(["tracks.splitStereoMono", "tracks.splitStereo", "tracks.makeStereo", "tracks.swapChannels"])),
                .submenu("Align", Edit.Alignment.allCases.filter { $0 != .endToEnd }.map { .command(CommandID("tracks.align.\($0)")) } + [.separator, .command("tracks.alignMoveSelection")]),
                .submenu("Keep All Tracks in Sync", ids(["tracks.syncLock", "-", "tracks.syncLockGroup", "tracks.syncLockUngroup", "-", "tracks.rippleTrack"])),
                .separator,
            ] + ids(["view.panel.effectsRack", "tracks.transcribe", "-"]) + [
                .submenu("Advanced", ids(["tracks.resample", "tracks.setTempo", "tracks.projectRate"])),
            ]
        case "Window":
            return [
                .system("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: minimizeKey.key, modifiers: minimizeKey.modifiers),
                .system("Zoom", #selector(NSWindow.performZoom(_:)), key: ""),
                .separator,
                .system("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), key: ""),
            ]
        case "Help":
            return ids(["help.helpWindow", "tools.commandPalette", "-", "help.welcome", "help.quickStart", "help.quickStartNew", "-", "help.shortcuts", "help.permissions", "help.formats", "help.scripting", "help.releaseNotes", "help.acknowledgements", "-", "help.reportProblem"])
        case "Effects":
            return EffectMenus.effectsMenu()
        default:
            return []
        }
    }

    /// The Snap menu: the everyday choices, edge snapping, then More Units (C-19).
    static func snapNodes() -> [MenuNode] {
        SnapMode.everyday.map { .command(CommandID("view.snap.\($0.id)")) } + [
            .separator,
            .command("view.snapEdges"),
            .separator,
            .submenu("More Units", SnapMode.allCases.filter { !SnapMode.everyday.contains($0) }.map { .command(CommandID("view.snap.\($0.id)")) }),
        ]
    }

    /// Saved layouts, applied to the front window only (C-28).
    static func layoutsNode() -> MenuNode {
        .dynamic("Layouts") { m in
            for (n, _) in Workspace.numbered { m.addItem(MenuDispatcher.shared.item(for: CommandID("view.workspace.\(n)"))) }
            let custom = WorkspaceManager.shared.custom
            if !custom.isEmpty { m.addItem(.separator()) }
            for w in custom {
                let item = NSMenuItem(title: w.name, action: #selector(WorkspaceMenuTarget.apply(_:)), keyEquivalent: "")
                item.target = WorkspaceMenuTarget.shared
                item.representedObject = w.name
                m.addItem(item)
            }
            m.addItem(.separator())
            m.addItem(MenuDispatcher.shared.item(for: "view.saveWorkspace"))
        }
    }

    static var minimizeKey: (key: String, modifiers: NSEvent.ModifierFlags) {
        let s = CommandRegistry.shared.shortcut(for: "window.minimize")
        return (s?.key ?? "m", s?.modifierFlags ?? [.command])
    }

    /// Every command reachable from the visible menus.
    static func visibleCommandIDs() -> Set<CommandID> {
        var out = Set<CommandID>()
        func walk(_ nodes: [MenuNode]) {
            for n in nodes {
                switch n {
                case let .command(id): out.insert(id)
                case let .submenu(_, c): walk(c)
                default: break
                }
            }
        }
        walk(appMenu())
        for t in menuOrder { walk(builtIn(t)) }
        walk(layoutNodesForReachability)
        return out
    }

    /// Layout commands live in a dynamic submenu; listed here so reachability checks see them.
    static var layoutNodesForReachability: [MenuNode] {
        Workspace.numbered.map { .command(CommandID("view.workspace.\($0.number)")) } + [.command("view.saveWorkspace")]
    }

    /// Hidden items that keep shortcuts working for commands that aren't in a visible menu (arrows,
    /// aliases, Audacity keys) and for second shortcuts such as ⌘F for Search (C-04).
    static func hiddenShortcutItems() -> [NSMenuItem] {
        let reg = CommandRegistry.shared
        let visible = visibleCommandIDs()
        var items: [NSMenuItem] = []
        for c in reg.ordered where !visible.contains(c.id) && reg.shortcut(for: c.id) != nil {
            let item = MenuDispatcher.shared.item(for: c.id)
            item.isHidden = true
            item.allowsKeyEquivalentWhenHidden = true
            items.append(item)
        }
        for (id, s) in reg.alternateShortcuts() where reg.command(id) != nil {
            let item = MenuDispatcher.shared.item(for: id)
            let eq = s.menuEquivalent
            item.keyEquivalent = eq.key
            item.keyEquivalentModifierMask = eq.modifiers
            item.isHidden = true
            item.allowsKeyEquivalentWhenHidden = true
            items.append(item)
        }
        return items
    }
}

/// Target for Open Recent items.
@MainActor
final class RecentOpener: NSObject {
    static let shared = RecentOpener()
    @objc func open(_ sender: NSMenuItem) {
        if let u = sender.representedObject as? URL { AppController.shared.host?.open(urls: [u]) }
    }

    @objc func clear(_ sender: Any?) { AppController.shared.host?.clearRecentDocuments() }

    static func populate(_ m: NSMenu) {
        for url in AppController.shared.host?.recentDocumentURLs() ?? [] {
            let item = NSMenuItem(title: url.deletingPathExtension().lastPathComponent, action: #selector(RecentOpener.open(_:)), keyEquivalent: "")
            item.target = RecentOpener.shared
            item.representedObject = url
            item.image = NSWorkspace.shared.icon(forFile: url.path)
            item.image?.size = NSSize(width: 16, height: 16)
            m.addItem(item)
        }
        if !m.items.isEmpty { m.addItem(.separator()) }
        let clear = NSMenuItem(title: "Clear Menu", action: #selector(RecentOpener.clear(_:)), keyEquivalent: "")
        clear.target = RecentOpener.shared
        m.addItem(clear)
    }
}

/// Target for custom workspace items.
@MainActor
final class WorkspaceMenuTarget: NSObject {
    static let shared = WorkspaceMenuTarget()
    @objc func apply(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let w = WorkspaceManager.shared.all.first(where: { $0.name == name }) else { return }
        WorkspaceManager.shared.apply(w, to: AppController.shared.currentDocument)
    }
}

/// Tools ▸ Apply Macro contents (filled by the macros integration).
@MainActor
public enum MacroMenu {
    public static var populate: (NSMenu) -> Void = { _ in }
}
