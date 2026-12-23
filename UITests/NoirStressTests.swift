import XCTest

/// Aggressive on-screen stress pass to flush out crashes (drives the real GUI; owner's OK only, SoniqueOnScreen
/// scheme). Never presses Record and never opens the microphone.
final class NoirStressTests: XCTestCase {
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

    private func pause(_ s: Double = 0.4) { Thread.sleep(forTimeInterval: s) }

    @discardableResult
    private func alive(_ step: String) -> Bool {
        let ok = app.state != .notRunning
        if !ok { XCTFail("Sonique quit or crashed at: \(step)"); shot("CRASH-\(step)") }
        return ok
    }

    private func button(_ label: String) -> XCUIElement {
        let ids = ["Split": "deck.split", "Effect": "deck.effects", "Play": "deck.play", "Pause": "deck.play"]
        if let id = ids[label] { return app.buttons.matching(identifier: id).firstMatch }
        return app.buttons[label].firstMatch
    }

    private func tap(_ label: String, _ step: String, wait: Double = 0.4) {
        // The rebuilt console has no Stop key: Stop and Go Back is ⌥Space.
        if label == "deck.stop" { app.typeKey(" ", modifierFlags: .option); pause(wait); alive(step); return }
        // Previous and next marker are ⌥← and ⌥→ (Playback menu).
        if label == "deck.nextLabel" { app.typeKey(.rightArrow, modifierFlags: .option); pause(wait); alive(step); return }
        if label == "deck.previousLabel" { app.typeKey(.leftArrow, modifierFlags: .option); pause(wait); alive(step); return }
        // Transcribe… lives in the workflow bar's More ▾ menu.
        if label == "deck.transcribe" {
            let moreKey = app.menuButtons["workflow.more"].firstMatch
            if moreKey.waitForExistence(timeout: 3) { moreKey.click() } else { XCTFail("Missing More at \(step)") }
            pause(0.3)
            let m = app.menuItems["Transcribe…"].firstMatch
            if m.waitForExistence(timeout: 2) { m.click() } else { app.typeKey(.escape, modifierFlags: []) }
            pause(wait); alive(step); return
        }
        let b = button(label)
        if b.waitForExistence(timeout: 3) { b.click() } else { XCTFail("Missing button '\(label)' at \(step)") }
        pause(wait)
        alive(step)
    }

    private func key(_ k: String, _ mods: XCUIElement.KeyModifierFlags = [], _ step: String) {
        app.typeKey(k, modifierFlags: mods)
        pause(0.35)
        alive(step)
    }

    private func openDemo() {
        app.typeKey("p", modifierFlags: [.command, .shift])
        pause(0.8)
        app.typeText("Open the Demo Project")
        pause(0.6)
        app.typeKey(.return, modifierFlags: [])
        pause(3.5)
        alive("open demo")
    }

    @MainActor
    func testStress() throws {
        openDemo()
        let window = app.windows.firstMatch
        let frame = window.frame
        shot("s01-demo")

        // 1. Rapid play / stop and seeking while playing (click across the overview strip).
        for i in 0..<6 {
            tap("deck.play", "play \(i)", wait: 0.6)
            tap("deck.stop", "stop \(i)", wait: 0.2)
        }
        tap("deck.play", "play for seeking", wait: 0.5)
        let overview = app.otherElements["Project overview"].firstMatch
        for f in [0.1, 0.8, 0.02, 0.5, 0.99, 0.0, 0.3] {
            if overview.exists {
                overview.coordinate(withNormalizedOffset: CGVector(dx: f, dy: 0.5)).click()
            }
            pause(0.5)
            alive("seek \(f) while playing")
        }
        tap("strip.start", "lens start while playing", wait: 0.5)
        tap("strip.end", "lens end while playing", wait: 1.0)
        tap("strip.start", "lens start again", wait: 0.5)
        for _ in 0..<4 { tap("deck.nextLabel", "next label playing", wait: 0.3) }
        for _ in 0..<5 { tap("deck.previousLabel", "prev label playing", wait: 0.3) }
        shot("s02-seeking")
        // Loop on while playing, then off.
        let loop = app.switches.firstMatch
        if loop.exists { loop.click(); pause(1.5); alive("loop on"); loop.click(); pause(0.4); alive("loop off") }
        tap("deck.play", "pause", wait: 0.4)
        tap("deck.play", "resume", wait: 0.8)
        tap("deck.stop", "stop after resume")

        // 2. Keyboard transport.
        key(" ", [], "space play")
        pause(0.8)
        key(" ", [], "space stop")
        app.typeKey(.end, modifierFlags: []); pause(0.3); alive("End key")
        app.typeKey(.home, modifierFlags: []); pause(0.3); alive("Home key")
        for _ in 0..<5 { app.typeKey(.rightArrow, modifierFlags: []); pause(0.1) }
        alive("arrows")

        // 3. Timeline: click and drag selections, edits, undo/redo.
        let x0 = frame.minX + frame.width * 0.35, x1 = frame.minX + frame.width * 0.55, y = frame.minY + frame.height * 0.16
        let start = window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x0 - frame.minX, dy: y - frame.minY))
        let end = window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x1 - frame.minX, dy: y - frame.minY))
        start.click(forDuration: 0.1, thenDragTo: end)
        pause(0.5); alive("drag select")
        shot("s03-selection")
        tap("deck.split", "split button")
        key("d", .command, "duplicate")
        key("b", .command, "split ⌘B")
        key("z", .command, "undo 1")
        key("z", .command, "undo 2")
        key("z", [.command, .shift], "redo")
        tap("title.undo", "undo key")
        tap("deck.play", "play selection", wait: 1.0)
        tap("deck.stop", "stop selection")
        key("a", .command, "select all")
        key("z", .command, "undo after select all")

        // 4. Track headers: mute / solo / knob drags.
        for label in ["Mute", "Solo"] {
            let chips = app.buttons.matching(identifier: label)
            for i in 0..<min(chips.count, 3) { chips.element(boundBy: i).click(); pause(0.2); alive("\(label) \(i)") }
        }
        let gain = app.otherElements["Volume"].firstMatch
        if gain.exists {
            let c = gain.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            c.click(forDuration: 0.1, thenDragTo: c.withOffset(CGVector(dx: 0, dy: -60)))
            pause(0.3); alive("gain drag up")
            c.click(forDuration: 0.1, thenDragTo: c.withOffset(CGVector(dx: 0, dy: 120)))
            pause(0.3); alive("gain drag down")
        }
        XCTAssertTrue(app.descendants(matching: .any)["deck.master"].firstMatch.exists, "the MASTER knob is one adjustable element")
        shot("s04-headers")

        // 5. Panels toggled hard, with playback running.
        tap("deck.play", "play for panels", wait: 0.3)
        for i in 0..<4 {
            tap("workflow.mixer", "mixer \(i)", wait: 0.25)
            tap("workflow.effectsRack", "track effects \(i)", wait: 0.25)
            tap("deck.effects", "effect \(i)", wait: 0.25); app.typeKey(.escape, modifierFlags: [])
        }
        shot("s05-panels")
        for t in ["workflow.mixer", "workflow.effectsRack"] {
            let b = app.buttons[t].firstMatch
            if b.exists { b.click(); pause(0.2) }
        }
        tap("deck.stop", "stop after panels")

        // 6. Zoom hard, tools.
        for _ in 0..<10 { tap("timeline.zoomIn", "zoom in", wait: 0.1) }
        shot("s06-zoomed")
        for _ in 0..<14 { tap("timeline.zoomOut", "zoom out", wait: 0.1) }
        tap("timeline.fit", "fit")
        // Pointer tools are under Edit › Advanced now; Esc returns to selecting from anywhere.
        app.typeKey(.escape, modifierFlags: []); pause(0.2); alive("Esc")

        // 7. Add tracks.
        let add = app.buttons["timeline.addTrack"].firstMatch
        for kind in ["Audio Track", "Stereo Audio Track", "Marker Track"] {
            if add.waitForExistence(timeout: 2) {
                add.click(); pause(0.4)
                let item = app.menuItems[kind].firstMatch
                if item.waitForExistence(timeout: 2) { item.click() } else { app.typeKey(.escape, modifierFlags: []) }
                pause(0.5); alive("add \(kind)")
            }
        }
        shot("s07-added-tracks")
        key("z", .command, "undo add")

        // 8. Sheets open / close repeatedly.
        for i in 0..<3 {
            key("e", [.command, .shift], "export \(i)"); pause(0.6)
            app.typeKey(.escape, modifierFlags: []); pause(0.4); alive("close export \(i)")
            tap("deck.transcribe", "transcribe \(i)", wait: 0.6)
            app.typeKey(.escape, modifierFlags: []); pause(0.4); alive("close transcribe \(i)")
            key("p", [.command, .shift], "palette \(i)"); pause(0.4)
            app.typeKey(.escape, modifierFlags: []); pause(0.3); alive("close palette \(i)")
        }
        // Run an effect from the palette (Normalize) on the whole project.
        key("a", .command, "select all for effect")
        key("p", [.command, .shift], "palette effect"); pause(0.5)
        app.typeText("Normalize"); pause(0.5)
        app.typeKey(.return, modifierFlags: []); pause(1.5); alive("normalize sheet")
        shot("s08-normalize")
        app.typeKey(.return, modifierFlags: []); pause(2.5); alive("apply normalize")
        key("z", .command, "undo normalize")

        // 9. Full screen in and out, during playback.
        tap("deck.play", "play for fullscreen", wait: 0.4)
        key("f", [.control, .command], "fullscreen on"); pause(2.0)
        shot("s09-fullscreen")
        key("f", [.control, .command], "fullscreen off"); pause(2.0)
        tap("deck.stop", "stop after fullscreen")

        // 10. Close the project (don't save) and reopen the demo.
        key("w", .command, "close window"); pause(1.0)
        let dontSave = app.buttons["Don’t Save"].firstMatch
        if dontSave.waitForExistence(timeout: 2) { dontSave.click() } else {
            let alt = app.buttons["Delete"].firstMatch
            if alt.exists { alt.click() }
        }
        pause(1.0); alive("after close")
        openDemo()
        tap("deck.play", "play after reopen", wait: 1.5)
        tap("deck.stop", "stop after reopen")
        shot("s10-end")
        alive("end")
    }
}
