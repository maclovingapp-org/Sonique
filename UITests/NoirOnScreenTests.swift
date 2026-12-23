import XCTest

/// On-screen walkthrough of the Console Noir interface. It drives the real GUI, so it runs only with the
/// owner's OK (the SoniqueOnScreen scheme). Controls are found by accessibility identifier ("deck.play",
/// "title.undo"…). Every screenshot is of the Sonique window only (XCUIElement.screenshot), at the default
/// size, the minimum size and in full screen, so the real Liquid Glass can be compared with the references.
/// Never presses Record: the microphone is never opened.
final class NoirOnScreenTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    override func tearDownWithError() throws {
        if let app, app.state == .runningForeground { app.terminate() }
    }

    private func launch(size: String?) {
        app = XCUIApplication()
        app.launchArguments += ["-SkipOnboarding", "YES", "-ApplePersistenceIgnoreState", "YES"]
        if let size { app.launchArguments += ["-NoirWindowSize", size] }
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
        openDemo()
    }

    /// Opens the demo project through the command palette.
    private func openDemo() {
        app.typeKey("p", modifierFlags: [.command, .shift])
        pause(1)
        app.typeText("demo")
        pause(0.8)
        app.typeKey(.return, modifierFlags: [])
        pause(4)
        alive("open demo")
    }

    private var window: XCUIElement { app.windows.firstMatch }

    /// A screenshot of the Sonique window only (never the desktop).
    private func shot(_ name: String) {
        // window.screenshot() can't find the display on a Mac with more than one screen; crop the main
        // screen's capture to the window instead.
        let full = XCUIScreen.main.screenshot().image
        var image = full
        if window.exists, let cg = full.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let scale = CGFloat(cg.width) / max(full.size.width, 1)
            let f = window.frame
            if let c = cg.cropping(to: CGRect(x: f.minX * scale, y: f.minY * scale, width: f.width * scale, height: f.height * scale)) {
                image = NSImage(cgImage: c, size: f.size)
            }
        }
        let a = XCTAttachment(image: image)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func pause(_ s: Double = 0.8) { Thread.sleep(forTimeInterval: s) }

    private func alive(_ step: String) {
        XCTAssertNotEqual(app.state, .notRunning, "Sonique quit or crashed at: \(step)")
    }

    /// Playback › Stop and Go Back (⌥Space): the rebuilt console has no Stop key; Play pauses.
    private func stop(_ step: String) {
        app.typeKey(" ", modifierFlags: .option)
        pause()
        alive(step)
    }

    /// A menu item in the workflow bar's More ▾ menu.
    private func more(_ item: String, _ step: String) {
        let moreKey = app.menuButtons["workflow.more"].firstMatch
        if moreKey.waitForExistence(timeout: 4) { moreKey.click() } else { XCTFail("Missing More at \(step)") }
        pause(0.5)
        let m = app.menuItems[item].firstMatch
        if m.waitForExistence(timeout: 3) { m.click() } else { XCTFail("Missing More item '\(item)' at \(step)") }
        pause()
        alive(step)
    }

    private func press(_ id: String, _ step: String) {
        let b = app.buttons[id].firstMatch
        if b.waitForExistence(timeout: 4) { b.click() } else { XCTFail("Missing control '\(id)' at \(step)") }
        pause()
        alive(step)
    }

    @MainActor
    func testDefaultSize() throws {
        launch(size: "1200x760")
        shot("default-01-editor")

        // Transport and the strip.
        press("deck.play", "play")
        pause(1.5)
        shot("default-02-playing")
        press("strip.start", "go to start while playing")
        XCTAssertTrue(app.buttons["deck.play"].firstMatch.label == "Pause", "go to start stopped playback")
        press("deck.play", "pause")
        shot("default-03-paused")
        stop("stop")
        press("strip.end", "go to end")
        press("strip.start", "go to start")
        app.typeKey(.rightArrow, modifierFlags: .option)
        app.typeKey(.leftArrow, modifierFlags: .option)
        alive("next and previous marker")

        // Edit keys and Undo.
        press("deck.split", "split")
        press("title.undo", "undo")
        press("title.redo", "redo")
        press("title.undo", "undo again")
        press("title.undo", "undo past the start")
        XCTAssertTrue(app.staticTexts["Voice"].firstMatch.waitForExistence(timeout: 3), "Undo removed the demo project's tracks")

        // Effect picker, panels.
        press("deck.effects", "effect picker")
        shot("default-04-effect-picker")
        app.typeKey(.escape, modifierFlags: [])
        pause()
        press("workflow.mixer", "mixer")
        shot("default-05-mixer")
        press("workflow.mixer", "mixer off")
        more("Loudness", "loudness")
        shot("default-06-loudness")
        press("workflow.effectsRack", "track effects")
        press("workflow.inspector", "inspector")
        shot("default-07-inspector")
        press("workflow.inspector", "inspector off")

        // Sheets and the palette.
        more("Transcribe…", "transcribe")
        shot("default-08-transcribe")
        app.typeKey(.escape, modifierFlags: [])
        pause()
        press("title.export", "export")
        shot("default-09-export")
        app.typeKey(.escape, modifierFlags: [])
        pause()
        press("title.search", "palette")
        shot("default-10-palette")
        app.typeKey(.escape, modifierFlags: [])
        pause()
        alive("end")
    }

    @MainActor
    func testMinimumSize() throws {
        launch(size: "880x600")
        shot("minimum-01-editor")
        press("deck.play", "play")
        pause(1.2)
        shot("minimum-02-playing")
        stop("stop")
        press("workflow.mixer", "mixer drawer")
        shot("minimum-03-mixer-drawer")
        press("workflow.mixer", "mixer off")
        press("workflow.effectsRack", "track effects drawer")
        shot("minimum-04-side-drawer")
        app.typeKey(.escape, modifierFlags: [])
        pause()
        alive("end")
    }

    @MainActor
    func testFullScreen() throws {
        launch(size: nil)
        app.typeKey("f", modifierFlags: [.control, .command])
        pause(2.5)
        shot("fullscreen-01-editor")
        press("deck.play", "play")
        pause(1.5)
        shot("fullscreen-02-playing")
        stop("stop")
        app.typeKey("f", modifierFlags: [.control, .command])
        pause(2)
        alive("end")
    }
}
