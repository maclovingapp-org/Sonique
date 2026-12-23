import AppKit
import SwiftUI
import Testing
@testable import SoniqueUI

/// Home, Settings and Help fit their minimum windows (BUILD_PROMPT §13.2), and the behaviour of the
/// Settings search, the command palette, the release notes and the Quick Start coach. Offscreen only.
@MainActor
@Suite(.serialized) struct HomeSettingsFitTests {
    static func measured<V: View>(_ view: V, in size: CGSize) -> CGSize {
        NSHostingController(rootView: view).sizeThatFits(in: size)
    }

    static func expectFits<V: View>(_ view: V, in size: CGSize, _ what: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let got = measured(view, in: size)
        #expect(got.width <= size.width + 0.5 && got.height <= size.height + 0.5, "\(what) wants \(got) in \(size)", sourceLocation: sourceLocation)
    }

    @Test func homeFitsItsMinimumWindow() {
        Self.expectFits(HomeView(), in: CGSize(width: 820, height: 560), "Home")
        Self.expectFits(HomeView(), in: CGSize(width: 1040, height: 680), "Home")
    }

    @Test func everySettingsPaneFitsTheMinimumWindow() {
        for pane in SettingsPane.allCases {
            let nav = SettingsNavigation()
            nav.selection = pane
            Self.expectFits(SettingsView(navigation: nav), in: CGSize(width: 720, height: 480), "Settings › \(pane.title)")
        }
    }

    @Test func everyHelpDocumentFitsTheMinimumWindow() {
        for doc in HelpDocument.allCases {
            Self.expectFits(HelpDocumentView(document: doc), in: CGSize(width: 640, height: 440), "Help › \(doc.title)")
        }
    }

    @Test func settingsHasTenPanesAndSearchFindsThem() {
        #expect(SettingsPane.allCases.count == 10)
        #expect(SettingsPane.matching("") == SettingsPane.allCases)
        #expect(SettingsPane.matching("buffer") == [.audioSetup])
        #expect(SettingsPane.matching("microphone") == [.audioSetup])
        #expect(SettingsPane.matching("contrast").contains(.appearance))
        #expect(SettingsPane.matching("macro").contains(.advanced))
        #expect(SettingsPane.matching("count in") == [.recording])
        #expect(SettingsPane.matching("zzzz").isEmpty)
        #expect(SettingsPane.audioSetup.matchingKeywords("latency") == ["Latency correction"])
    }

    @Test func settingsRemembersTheLastPane() {
        let nav = SettingsNavigation()
        nav.selection = .shortcuts
        #expect(SettingsNavigation().selection == .shortcuts)
        nav.selection = .general
    }

    @Test func paletteShowsRecentThenSuggested() {
        let saved = CommandPaletteModel.recentIDs
        defer { CommandPaletteModel.recentIDs = saved }
        CommandPaletteModel.recentIDs = ["edit.split", "view.zoomIn"]
        let model = CommandPaletteModel()
        let sections = model.sections
        #expect(sections.map(\.title) == ["Recent", "Suggested"])
        #expect(sections[0].items.map(\.id) == ["edit.split", "view.zoomIn"])
        // Suggested leaves out what Recent already shows.
        #expect(!sections[1].items.contains { $0.id == "edit.split" })
        #expect(sections[1].items.contains { $0.id == "file.importAudio" })
        // Without a project, document commands are listed but dimmed with a reason.
        #expect(sections[1].items.first { $0.id == "edit.split" } == nil)
        #expect(sections[0].items[0].disabledReason == "Open a project first")
    }

    @Test func paletteSearchPutsRunnableCommandsFirst() {
        let model = CommandPaletteModel()
        model.query = "settings"
        let items = model.items
        #expect(!items.isEmpty)
        if let firstDisabled = items.firstIndex(where: { $0.disabledReason != nil }) {
            #expect(items[firstDisabled...].allSatisfy { $0.disabledReason != nil })
        }
    }

    @Test func paletteSelectionWrapsAround() {
        let model = CommandPaletteModel()
        model.move(-1, count: 5)
        #expect(model.selectedIndex == 4)
        model.move(1, count: 5)
        #expect(model.selectedIndex == 0)
        model.move(8, count: 5, wrap: false)
        #expect(model.selectedIndex == 4)
    }

    @Test func releaseNotesComeFromTheChangelog() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("../../CHANGELOG.md").standardizedFileURL
        let notes = ReleaseNotes.parse(try String(contentsOf: url, encoding: .utf8))
        #expect(!notes.isEmpty)
        #expect(notes.allSatisfy { !$0.version.isEmpty && !$0.lines.isEmpty })
        #expect(notes.allSatisfy { !$0.version.contains("—") })
        let sample = ReleaseNotes.parse("# Changelog\n\n## 1.2.0 — 2026-12-01\n\n- Faster export.\n- New deck.\n\n## v1.1.0\n- Fix.\n")
        #expect(sample == [ReleaseNote(version: "1.2.0", date: ReleaseNotes.formatDate("2026-12-01"), lines: ["Faster export.", "New deck."]),
                           ReleaseNote(version: "1.1.0", date: nil, lines: ["Fix."])])
    }

    @Test func helpSearchFindsDocuments() {
        #expect(HelpDocument.matching("flac") == [.formats])
        #expect(HelpDocument.matching("microphone").contains(.permissions))
        #expect(HelpDocument.matching("") == HelpDocument.allCases)
    }

    @Test func homeHasNoBlankTemplateAndOpensAudio() {
        #expect(!ProjectTemplate.homeTemplates.contains(.empty))
        #expect(HomeView.canOpen(URL(fileURLWithPath: "/tmp/a.sonique")))
        #expect(HomeView.canOpen(URL(fileURLWithPath: "/tmp/a.wav")))
        #expect(!HomeView.canOpen(URL(fileURLWithPath: "/tmp/a.txt")))
    }

    @Test func coachCardsSitNextToTheirControlsInsideTheWindow() {
        for size in [CGSize(width: 880, height: 600), CGSize(width: 1200, height: 760), CGSize(width: 2560, height: 1440)] {
            let region = CGSize(width: size.width - 24, height: size.height - 70)
            for step in 0..<QuickStartCoach.steps.count {
                let target = QuickStartCoach.target(step: step, window: size, headerWidth: 232)
                #expect(CGRect(origin: .zero, size: size).contains(target), "step \(step) target \(target) outside \(size)")
                let card = QuickStartCoach.cardFrame(for: target.offsetBy(dx: 0, dy: -70), in: region)
                #expect(card.minX >= 0 && card.maxX <= region.width && card.minY >= 0 && card.maxY <= region.height, "card \(card) at \(size)")
            }
        }
    }

    @Test func coachStepsUseTheKeymap() {
        let split = QuickStartCoach.steps[1].body
        if let s = ConsoleShortcuts.display("edit.split") { #expect(split.contains(s)) }
        #expect(QuickStartCoach.steps.allSatisfy { !$0.body.contains("—") && !$0.body.contains("bottom bar") })
    }
}
