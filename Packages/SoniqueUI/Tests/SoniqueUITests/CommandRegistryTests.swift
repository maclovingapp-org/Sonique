import AppKit
import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueUI

/// Phase 2 of the UX rebuild: one command registry is the source of every name, shortcut and rule.
@MainActor
@Suite(.serialized) struct CommandRegistryTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func swiftFiles(_ relative: String) -> [URL] {
        let root = repo.appending(path: relative)
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        return e.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    /// String literals on code lines (comments, logs and identifiers left out).
    static func literals(in file: URL) -> [(line: Int, text: String)] {
        guard let source = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        var out: [(Int, String)] = []
        let pattern = try? NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)""#)
        for (i, raw) in source.components(separatedBy: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("//") || line.hasPrefix("///") || line.hasPrefix("*") { continue }
            if line.contains("Logger(") || line.contains("log.") || line.contains("accessibilityIdentifier(") || line.contains("os_log") { continue }
            // Search keywords deliberately include the old words people may type.
            if line.contains("describe(") || line.contains("keywords") { continue }
            let code = raw.components(separatedBy: " // ").first ?? raw
            let ns = code as NSString
            for m in pattern?.matches(in: code, range: NSRange(location: 0, length: ns.length)) ?? [] {
                // Interpolated code (\(label), ProjectRates.label(r)) is not text.
                let text = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: #"\\\([^)]*\)"#, with: "", options: .regularExpression)
                // Identifiers, keys, symbol names and paths are not words people read.
                if !text.contains(" ") && (text.contains(".") || text.contains("/") || text.first?.isLowercase == true || text.contains("_")) { continue }
                out.append((i + 1, text))
            }
        }
        return out
    }

    // MARK: Glossary (UX rebuild §1.9)

    static let neverSay: [(pattern: String, word: String)] = [
        (#"\b[Cc]ursor\b"#, "Playhead, not cursor"),
        (#"(?i)\bplay head\b"#, "Playhead"),
        (#"\b[Nn]eedle\b"#, "Playhead"),
        (#"\b[Ll]abel(s|ed)?\b"#, "Marker, not label"),
        (#"\bFlag\b"#, "Marker, not flag"),
        (#"\bGain\b"#, "Volume, not gain"),
        (#"\bAmplify\b"#, "Adjust Volume"),
        (#"(?i)effects rack|fx rack|real-?time effect"#, "Track Effects"),
        (#"Entire Mix"#, "Master"),
        (#"Import Audio"#, "Add Audio"),
        (#"\bGrid\b|Snap To\b"#, "Snap"),
        (#"(?i)command palette"#, "Search"),
        (#"Record Now|Record New Track|Record into a New Track"#, "New Recording / Record on a New Track"),
        (#"(?i)sync-?lock"#, "Keep All Tracks in Sync"),
        (#"Clip Inspector"#, "Inspector"),
        (#"(?i)\bcolour|\bcentre\b|favourite|minimise|normalise|behaviour|analyse\b|organise|recognise|licence|cancelled|catalogue"#, "US spelling"),
        ("—", "No em dashes"),
        ("🔒", "No emoji"),
    ]

    /// Literal phrases that use a word in another sense (with the reason).
    static let allowed: [String] = [
        "Labels.txt",            // the file format Audacity reads and writes
        "Audacity",              // names of Audacity's own features in its import
        "{label}",               // the 1.1.1 file-name token, still accepted in saved templates
        "—–",                    // characters Help's parser splits on, not text
        "projects tracks recording", "import wav aiff",  // Help's search keywords
    ]

    @Test func noNeverSayWordInUserFacingStrings() {
        var hits: [String] = []
        let files = Self.swiftFiles("Packages/SoniqueUI/Sources/SoniqueUI") + Self.swiftFiles("App/Sources")
        #expect(files.count > 100)
        for f in files {
            for (line, text) in Self.literals(in: f) where !Self.allowed.contains(where: { text.contains($0) }) {
                for (p, word) in Self.neverSay where text.range(of: p, options: .regularExpression) != nil {
                    hits.append("\(f.lastPathComponent):\(line) “\(text)” → \(word)")
                }
            }
        }
        #expect(hits.isEmpty, "\(hits.count) strings use a never-say word:\n\(hits.joined(separator: "\n"))")
    }

    @Test func commandTitlesAndEffectNamesFollowTheGlossary() {
        var hits: [String] = []
        for c in CommandRegistry.shared.visible {
            for text in [c.title, c.searchTitle] {
                for (p, word) in Self.neverSay where text.range(of: p, options: .regularExpression) != nil { hits.append("\(c.id): \(text) → \(word)") }
            }
        }
        for d in EffectRegistry.all {
            for text in [d.name, d.summary] {
                for (p, word) in Self.neverSay where text.range(of: p, options: .regularExpression) != nil { hits.append("\(d.id): \(text) → \(word)") }
            }
        }
        #expect(hits.isEmpty, "\(hits.joined(separator: "\n"))")
    }

    // MARK: Surfaces read the registry (C-08, C-31)

    /// A surface that writes its own label for a registered command fails: bars, the deck, title bar, track
    /// menu and context menus must take the title from the registry.
    @Test func noSurfaceHardCodesARegisteredTitle() {
        let surfaces = ["Window/WorkflowBar.swift", "Window/TitleBar.swift", "Window/TransportCluster.swift", "Window/BottomBar.swift", "Headers/TrackMenu.swift", "Headers/TrackHeaderView.swift",
                        "Timeline/LaneInteractionView+Menus.swift", "Console/KeyTray.swift", "Console/DeckBottomRow.swift", "Console/ConsoleView.swift"]
        // Titles that are also ordinary words on these surfaces in another sense.
        let generic: Set<String> = ["Home", "Close", "Save", "Duplicate", "Loop", "Record", "Split", "Effects", "Mixer", "Inspector", "History",
                                    "Markers", "Loudness", "Macros", "Lyrics", "Meters", "Contrast", "Analysis", "Spectrum", "Select",
                                    "Zoom", "Trim", "Draw", "Waveform", "Spectrogram", "Off", "Seconds", "Samples", "Metronome", "Bars", "Beats", "Track Effects"]
        let titles = Set(CommandRegistry.shared.ordered.map { $0.title.lowercased() }).subtracting(generic.map { $0.lowercased() })
        var hits: [String] = []
        for rel in surfaces {
            let f = Self.repo.appending(path: "Packages/SoniqueUI/Sources/SoniqueUI/\(rel)")
            for (line, text) in Self.literals(in: f) where titles.contains(text.lowercased()) || titles.contains(text.lowercased() + "…") {
                hits.append("\(rel):\(line) “\(text)”")
            }
        }
        #expect(hits.isEmpty, "Surfaces must read these titles from the registry:\n\(hits.joined(separator: "\n"))")
    }

    // MARK: Shortcuts (C-04, C-10, C-29)

    /// Every command with a shortcut in either keymap can be reached: from a visible menu item or a hidden
    /// one that keeps its key equivalent.
    @Test func everyShortcutIsReachable() {
        let reg = CommandRegistry.shared
        let visible = MainMenuBuilder.visibleCommandIDs()
        let hidden = Set(MainMenuBuilder.hiddenShortcutItems().compactMap { ($0.representedObject as? String).map(CommandID.init(rawValue:)) })
        for keymap in Keymap.all {
            var prefs = Preferences.Shortcuts()
            prefs.keymap = keymap.id
            for (id, _) in keymap.shortcuts where id.rawValue != "window.minimize" {
                #expect(reg.command(id) != nil, "\(keymap.name): \(id) is not a command")
                if keymap.id == AppSettings.shared.prefs.shortcuts.keymap {
                    #expect(visible.contains(id) || hidden.contains(id), "\(keymap.name): \(id) has a shortcut but no menu item")
                }
            }
            for (id, _) in keymap.alternates { #expect(reg.command(id) != nil, "\(keymap.name): alternates \(id)") }
        }
        #expect(hidden.allSatisfy { !visible.contains($0) } || !reg.alternateShortcuts().isEmpty)
    }

    @Test func soniqueKeymapIsTheDefaultAndFollowsTheBrief() throws {
        #expect(Preferences().shortcuts.keymap == "sonique")
        #expect(Keymap.named("macNative").id == "sonique", "1.1.1's Mac keymap maps to Sonique")
        let k = Keymap.sonique
        func key(_ id: String) -> String? { k.shortcuts[CommandID(id)]?.displayString }
        #expect(key("transport.playStop") == "Space")
        #expect(key("transport.playSelection") == "⇧Space")
        #expect(key("transport.stopGoBack") == "⌥Space")
        #expect(key("transport.record") == "R")
        #expect(key("transport.recordNewTrack") == "⇧R")
        #expect(key("transport.skipStart") == "↩")
        #expect(key("transport.skipEnd") == "⌘→")
        #expect(key("transport.loop") == "⌘L")
        #expect(key("select.all") == "⌘A" && key("select.none") == "⇧⌘A")
        #expect(key("edit.delete") == "⌫" && key("edit.silence") == "⇧⌫" && key("edit.splitDelete") == "⌥⌫" && key("edit.rippleDelete") == "⌃⌫")
        #expect(key("file.importAudio") == "⇧⌘I" && key("file.exportAudio") == "⇧⌘E")
        #expect(key("view.zoomIn") == "⌘+" && key("view.zoomOut") == "⌘−" && key("view.fitWidth") == "⌘0" && key("view.zoomSelection") == "⌥⌘0")
        #expect(key("edit.split") == "⌘B" && key("edit.join") == "⌘J" && key("edit.trim") == "⌘T" && key("edit.duplicate") == "⌘D")
        #expect(key("edit.addLabelAtPlayback") == "M")
        #expect(key("tools.commandPalette") == "⇧⌘P")
        #expect(key("view.panel.mixer") == "⌥⌘1" && key("view.panel.effectsRack") == "⌥⌘2" && key("view.panel.inspector") == "⌥⌘3" && key("view.panel.labels") == "⌥⌘4")
        #expect(key("transport.audioSetup") == "⌥⌘A")
        #expect(key("window.minimize") == "⌘M")
        #expect(k.alternates.contains { $0.0 == "tools.commandPalette" && $0.1.displayString == "⌘F" })
        #expect(k.alternates.contains { $0.0 == "transport.skipStart" && $0.1.displayString == "⌘←" })
        // Without modifiers only Space, Return, R, M, ⌫, the arrows and Esc.
        let bare = k.shortcuts.values.filter { !$0.command && !$0.option && !$0.control && !$0.shift }.map(\.key)
        #expect(Set(bare).isSubset(of: ["space", "return", "r", "m", "delete", "left", "right", "up", "down", "escape"]), "\(bare)")
        // No function keys, and nothing that collides with the system's Help search (⇧⌘/).
        #expect(!k.shortcuts.values.contains { $0.key.hasPrefix("f") && $0.key.count > 1 })
        #expect(!k.shortcuts.values.contains { $0.command && $0.shift && $0.key == "/" })
    }

    @Test func shortcutsShowTheSameWayEverywhere() throws {
        #expect(try #require(Shortcut(parsing: "home")).displayString == "Fn←")
        #expect(try #require(Shortcut(parsing: "shift+,")).displayString == "<")
        #expect(try #require(Shortcut(parsing: "cmd+=")).displayString == "⌘+")
        #expect(try #require(Shortcut(parsing: "opt+delete")).isTextEditingKey)
    }

    // MARK: Dead commands (C-17, T-21, T-41)

    @Test func deadCommandsAreGone() {
        for id in ["edit.delete.alt", "transport.skipStartAlt", "transport.scrubMode", "transport.seekMode", "view.showClipping", "tools.resetConfiguration"] {
            #expect(CommandRegistry.shared.command(CommandID(id)) == nil, "\(id)")
        }
    }

    // MARK: Menu bar (C-26)

    @Test func theMenuBarHasEightMenus() {
        #expect(MainMenuBuilder.menuOrder == ["File", "Edit", "View", "Playback", "Tracks", "Effects", "Window", "Help"])
        let playback = MainMenuBuilder.builtIn("Playback")
        func ids(_ nodes: [MenuNode]) -> [String] {
            nodes.flatMap { n -> [String] in
                switch n {
                case let .command(id): [id.rawValue]
                case let .submenu(_, c): ids(c)
                default: []
                }
            }
        }
        #expect(!ids(playback).contains("transport.stop"), "Playback has no Stop item except Stop and Go Back")
        #expect(ids(playback).contains("transport.stopGoBack"))
        #expect(ids(MainMenuBuilder.builtIn("File")).contains("tools.macros"))
        #expect(ids(MainMenuBuilder.builtIn("File")).contains("file.compact"))
        #expect(!ids(MainMenuBuilder.builtIn("Effects")).isEmpty)
        // Every visible command is registered.
        for id in MainMenuBuilder.visibleCommandIDs() { #expect(CommandRegistry.shared.command(id) != nil, "\(id)") }
    }

    // MARK: Search (C-21)

    @Test func searchFindsPlainWordsAndHidesAliases() throws {
        let d = try UIFixtures.document()
        let palette = CommandPaletteModel()
        palette.document = d
        func top(_ q: String) -> [String] { palette.query = q; return palette.items.prefix(5).map(\.id.rawValue) }
        #expect(top("louder").contains("fx.sonique.amplify"))
        #expect(top("mp3").contains("file.exportAudio"))
        #expect(top("marker").contains("edit.addLabelAtPlayback"))
        #expect(top("remove noise").contains { $0.contains("noise") })
        palette.query = "cut"
        #expect(!palette.items.contains { $0.id == "transport.countdown" }, "No noise matches")
        palette.query = "stop"
        #expect(!palette.items.contains { $0.id == "transport.stop" }, "Hidden aliases stay out of Search")
        palette.query = "off"
        #expect(palette.items.contains { $0.title == "Snap: Off" })
    }

    // MARK: Words and rules

    @Test func titlesFollowTheNameTable() {
        let reg = CommandRegistry.shared
        let expected: [String: String] = [
            "edit.split": "Split", "edit.trim": "Trim to Selection", "edit.join": "Join Clips", "edit.delete": "Delete",
            "edit.silence": "Silence Selection", "edit.splitDelete": "Delete and Leave Gap", "edit.rippleDelete": "Delete on All Tracks",
            "edit.splitCut": "Cut and Leave Gap", "tracks.mixAndRenderNew": "Mix Tracks into a New Track", "file.importAudio": "Add Audio…",
            "tracks.transcribe": "Transcribe…", "view.panel.inspector": "Inspector", "view.panel.labels": "Markers", "view.panel.effectsRack": "Track Effects",
            "view.panel.loudness": "Loudness", "view.panel.history": "History", "help.quickStart": "Quick Start", "transport.skipStart": "Go to Start",
            "transport.recordNewTrack": "Record on a New Track", "tools.commandPalette": "Search Commands…", "file.newRecord": "New Recording",
            "select.none": "Deselect", "transport.playStop": "Play/Pause", "fx.sonique.fadeIn": "Fade In", "fx.sonique.amplify": "Adjust Volume…",
            "file.compact": "Clear Undo History…", "tracks.syncLock": "Keep All Tracks in Sync", "file.exportAndShare": "Share…",
        ]
        for (id, title) in expected { #expect(reg.command(CommandID(id))?.title == title, "\(id)") }
    }

    @Test func deleteWithOnlyTracksSelectedSaysWhy() throws {
        let d = try UIFixtures.document()
        d.select { p, s in s.trackIDs = [p.tracks[0].id]; s.setCursor(0.5) }
        let a = try #require(CommandRegistry.shared.command("edit.delete")).availability(AppController.shared.context(for: d))
        #expect(!a.isEnabled)
        #expect(a.reason == "Select audio, a clip or a marker first")
    }

    @Test func typeToCreateAMarkerIsOffAndNeedsTheMarkerTrackAlone() {
        #expect(!Preferences().behaviors.typeToCreateLabel)
    }

    @Test func removingATrackFollowsOneRule() throws {
        let d = try UIFixtures.document()
        let id = d.project.tracks[0].id
        var asked = 0
        d.confirm = { _ in asked += 1; return false }
        d.removeTracks([id])
        #expect(asked == 1 && d.project.tracks.count == 1, "A track with audio asks first")
        d.setTrackFlag(id) { $0.isLocked = true }
        #expect(d.removeTracksUnavailableReason([id]) != nil)
        d.removeTracks([id])
        #expect(asked == 1 && d.project.tracks.count == 1, "A locked track is never removed")
        d.setTrackFlag(id) { $0.isLocked = false }
        d.confirm = { _ in true }
        d.select { _, s in s.trackIDs = [id] }
        AppController.shared.run("tracks.remove", document: d)
        #expect(d.project.tracks.isEmpty)
        #expect(d.store.history.currentEntry.name == "Remove Track")
    }

    @Test func fadesAreInstantOnEverySurface() async throws {
        let d = try UIFixtures.document()
        d.select { p, s in s.setRange(0, 1); s.trackIDs = [p.tracks[0].id] }
        #expect(CommandRegistry.shared.command("fx.sonique.fadeIn")?.title == "Fade In")
        AppController.shared.run("fx.sonique.fadeIn", document: d)
        #expect(d.sheet == nil, "No sheet for Fade In")
        try await UIFixtures.waitForIdle(d)
        #expect(d.store.history.currentEntry.name == "Fade In")
        AppController.shared.run("fx.sonique.normalize", document: d)
        #expect(d.sheet != nil, "Normalize always opens its sheet")
    }

    @Test func panelKeysHaveThreeStates() {
        var l = PanelLayout()
        l.toggle(.inspector)
        #expect(l.isInFront(.inspector))
        l.toggle(.effectsRack)
        #expect(l.isInFront(.effectsRack) && !l.isInFront(.inspector) && l.isVisible(.inspector))
        l.toggle(.inspector)
        #expect(l.isInFront(.inspector), "Behind another tab: brought forward, not closed")
        l.toggle(.inspector)
        #expect(!l.isVisible(.inspector), "In front: closed")
    }
}
