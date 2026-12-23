import XCTest

/// Runs every safe menu command on the Quick Start demo and checks Sonique survives each one (drives the real
/// GUI; owner's OK only, SoniqueOnScreen scheme). Skips anything that records, opens the microphone, quits,
/// closes, opens file dialogs or reaches the network.
final class NoirMenuCrawlTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments += ["-SkipOnboarding", "YES", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
    }

    override func tearDownWithError() throws {
        if app.state == .runningForeground { app.terminate() }
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private let skipWords = ["Quit", "Record", "Timer", "Close", "Open", "Import", "Export", "Save", "Revert", "Print",
                             "Hide", "Minimize", "Zoom", "Enter Full Screen", "Exit Full Screen", "Check for Updates",
                             "Report", "Microphone", "Monitor", "Punch", "Overdub", "Rescan", "Latency", "Delete",
                             "Remove", "Website", "Support", "Privacy", "New", "Duplicate Window", "Bring All",
                             "Services", "Settings", "Preferences", "About", "Show Home", "Home", "Reveal",
                             "Script", "Macro", "Run", "Plugin", "Audio Unit", "Manage", "Library", "Libraries",
                             "Clear", "Reset", "Restore", "Keyboard Shortcuts", "Help", "Release Notes",
                             "Acknowledgements", "Permissions", "Welcome", "Quick Start", "Tile", "Move Window", "Tuner", "Input", "Listen"]

    private func openDemo() {
        app.typeKey("p", modifierFlags: [.command, .shift])
        Thread.sleep(forTimeInterval: 0.8)
        app.typeText("Open the Demo Project")
        Thread.sleep(forTimeInterval: 0.6)
        app.typeKey(.return, modifierFlags: [])
        Thread.sleep(forTimeInterval: 3.5)
    }

    /// Closes whatever a command opened (sheets, popovers, panels, extra windows) without saving.
    private func settle() {
        for _ in 0..<3 {
            if app.sheets.count > 0 || app.dialogs.count > 0 || app.popovers.count > 0 {
                app.typeKey(.escape, modifierFlags: [])
                Thread.sleep(forTimeInterval: 0.35)
            }
        }
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.exists && cancel.isHittable { cancel.click(); Thread.sleep(forTimeInterval: 0.3) }
        let dontSave = app.buttons["Don’t Save"].firstMatch
        if dontSave.exists { dontSave.click(); Thread.sleep(forTimeInterval: 0.3) }
    }

    /// Runs every safe command of one menu; returns the commands it ran.
    @MainActor private func crawl(_ menuTitle: String) {
        openDemo()
        app.typeKey("a", modifierFlags: .command)
        Thread.sleep(forTimeInterval: 0.3)
        let bar = app.menuBars.menuBarItems[menuTitle]
        guard bar.waitForExistence(timeout: 3) else { return XCTFail("No \(menuTitle) menu") }
        bar.click()
        Thread.sleep(forTimeInterval: 0.5)
        // Menu items share action identifiers (e.g. "performCommand:"), so address them by position and read
        // their visible title from the accessibility label, falling back to the title.
        let count = bar.menus.firstMatch.menuItems.count
        app.typeKey(.escape, modifierFlags: [])
        var ran = [String]()
        defer {
            let a = XCTAttachment(string: ran.joined(separator: "\n"))
            a.name = "ran-\(menuTitle)"
            a.lifetime = .keepAlways
            add(a)
        }
        for index in 0..<count {
            bar.click()
            Thread.sleep(forTimeInterval: 0.3)
            let item = bar.menus.firstMatch.menuItems.element(boundBy: index)
            let title = item.exists ? (item.label.isEmpty ? item.title : item.label) : ""
            // Only Sonique's own commands: third-party Audio Units in the Effects menu are not ours to crawl.
            guard item.exists, item.isEnabled, !title.isEmpty, item.menus.count == 0, item.identifier == "performCommand:",
                  !skipWords.contains(where: { title.localizedCaseInsensitiveContains($0) })
            else { app.typeKey(.escape, modifierFlags: []); Thread.sleep(forTimeInterval: 0.2); continue }
            item.click()
            Thread.sleep(forTimeInterval: 0.9)
            ran.append(title)
            if app.state == .notRunning { return XCTFail("Sonique crashed after \(menuTitle) › \(title)") }
            if app.sheets.count > 0 { shot("sheet-\(menuTitle)-\(title)") }
            settle()
            let play = app.buttons.matching(identifier: "deck.play").firstMatch
            if play.exists && play.label == "Pause" { app.typeKey(" ", modifierFlags: []) }
        }
        XCTAssertNotEqual(app.state, .notRunning)
    }

    // The eight menus of the rebuilt menu bar (UX rebuild §1.7); File, Window and Help hold only skipped items.
    @MainActor func testEditMenu() { crawl("Edit") }
    @MainActor func testViewMenu() { crawl("View") }
    @MainActor func testPlaybackMenu() { crawl("Playback") }
    @MainActor func testTracksMenu() { crawl("Tracks") }
    @MainActor func testEffectsMenu() { crawl("Effects") }
}
