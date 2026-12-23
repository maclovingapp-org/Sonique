import AppKit
import MaclovingKit
import MaclovingOnboarding
import SwiftUI
import Testing
@testable import Sonique
import SoniqueUI

/// Onboarding rules, plus offscreen PNGs for the owner's review and the Macloving listing. The PNGs are
/// written only when SONIQUE_SNAPSHOT_DIR is set (xcodebuild test TEST_RUNNER_SONIQUE_SNAPSHOT_DIR=<dir>).
/// Nothing is shown on screen, focus is never taken, and the microphone is never opened.
@MainActor
@Suite(.serialized) struct OnboardingAndScreenshotTests {
    /// Sonique is sandboxed, so files go to <container>/Data/tmp/<last path component of SONIQUE_SNAPSHOT_DIR>
    /// (~/Library/Containers/com.macloving.sonique/Data/tmp/…); copy them out from there.
    nonisolated static var snapshotDir: URL? {
        ProcessInfo.processInfo.environment["SONIQUE_SNAPSHOT_DIR"].map {
            FileManager.default.temporaryDirectory.appendingPathComponent(($0 as NSString).lastPathComponent, isDirectory: true)
        }
    }

    /// The test host shares its bundle ID with the installed Sonique, and macOS answers with that copy's icon.
    /// The screenshots must show this build's.
    private func useThisBuildsIcon() {
        let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        icon.size = NSSize(width: 512, height: 512) // the default 32 pt picks a small, blurry version
        NSApp.applicationIconImage = icon
    }

    @Test func onboardingFollowsTheRules() {
        let pages = SoniqueOnboarding.pages()
        #expect((2...4).contains(pages.count))
        #expect(pages.first?.id == "welcome")
        #expect(pages.last?.id == "done")
        #expect(pages.allSatisfy { !$0.isRequired }) // always skippable
        #expect(MaclovingOnboarding.welcomeTitle == "Welcome to Sonique")
    }

    @Test func onboardingCopyHasNoEmDashes() {
        let p = SoniqueOnboarding.microphone
        for text in [p.reason, p.instructions ?? ""] { #expect(!text.contains("—")) }
    }

    @Test(.enabled(if: snapshotDir != nil)) func writeOnboardingSnapshots() throws {
        let dir = Self.snapshotDir!.appendingPathComponent("onboarding", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        useThisBuildsIcon()
        // This Mac may already allow the microphone; a new user's hasn't, so the last one shows that state.
        let mic = SoniqueOnboarding.microphone
        let notYetAllowed = OnboardingPage.permission(OnboardingPermission(
            id: mic.id, name: mic.name, symbol: mic.symbol, reason: mic.reason, instructions: mic.instructions,
            settingsURL: mic.settingsURL, isGranted: { false }, request: {}))
        let flow = SoniqueOnboarding.pages()
        for index in 0...flow.count {
            let pages = index < flow.count ? flow : [flow[0], notYetAllowed, flow[2]]
            let start = index < flow.count ? index : 1
            for (label, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let window = ScreenshotRenderer.makeWindow(size: CGSize(width: 600, height: 500), appearance: name,
                                                           style: [.titled, .closable, .fullSizeContentView])
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.standardWindowButton(.miniaturizeButton)?.isHidden = true
                window.standardWindowButton(.zoomButton)?.isHidden = true
                window.contentView = NSHostingView(rootView: MaclovingOnboardingView(flow: OnboardingFlow(pages: pages, startAt: start)))
                ScreenshotRenderer.settle(window, seconds: 1.6)
                let rep = try #require(ScreenshotRenderer.capture(window))
                try ScreenshotRenderer.write(rep, to: dir.appendingPathComponent("\(index + 1)-\(label).png"))
                window.orderOut(nil)
            }
        }
    }

    /// The shared About window, light and dark, to check after a MaclovingKit update.
    @Test(.enabled(if: snapshotDir != nil)) func writeAboutSnapshots() throws {
        useThisBuildsIcon()
        let dir = Self.snapshotDir!.appendingPathComponent("about", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (label, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let host = NSHostingView(rootView: MaclovingAboutView())
            let window = ScreenshotRenderer.makeWindow(size: host.fittingSize, appearance: name, style: [.titled, .closable, .fullSizeContentView])
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.contentView = host
            ScreenshotRenderer.settle(window, seconds: 1)
            let rep = try #require(ScreenshotRenderer.capture(window))
            try ScreenshotRenderer.write(rep, to: dir.appendingPathComponent("\(label).png"))
            window.orderOut(nil)
        }
    }

    @Test(.enabled(if: snapshotDir != nil)) func writeListingScreenshots() async throws {
        let dir = Self.snapshotDir!.appendingPathComponent("listing", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let settings = AppSettings(defaults: UserDefaults(suiteName: "SoniqueScreenshots-\(UUID())") ?? .standard)
        let size = CGSize(width: 1440, height: 900)

        // 1. Editing: the demo project, voice clip selected, Effects panel open.
        let edit = try ScreenshotRenderer.demoDocument(settings: settings)
        edit.panels.show(.effectsRack)
        edit.fitToWidth()
        let editShot = try #require(await ScreenshotRenderer.projectWindow(model: edit, size: size, appearance: .aqua))
        try ScreenshotRenderer.write(editShot, to: dir.appendingPathComponent("1-editing.png"))

        // 2. Mixing, in dark mode: the mixer under the tracks.
        let mix = try ScreenshotRenderer.demoDocument(settings: settings)
        mix.panels.show(.mixer)
        mix.fitToWidth()
        let mixShot = try #require(await ScreenshotRenderer.projectWindow(model: mix, size: size, appearance: .darkAqua))
        try ScreenshotRenderer.write(mixShot, to: dir.appendingPathComponent("2-mixing.png"))
    }

    /// Every Home, Settings, Help and sheet screen, light and dark, for design review (not the listing).
    @Test(.enabled(if: snapshotDir != nil)) func writeScreenReview() async throws {
        let dir = Self.snapshotDir!.appendingPathComponent("review", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func shot<V: View>(_ name: String, _ view: V, size: CGSize) async throws {
            for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let window = ScreenshotRenderer.makeWindow(size: size, appearance: appearance)
                window.titlebarAppearsTransparent = true
                window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
                ScreenshotRenderer.settle(window, seconds: 0.4)
                try await Task.sleep(for: .milliseconds(400))
                ScreenshotRenderer.settle(window, seconds: 0.2)
                let rep = try #require(ScreenshotRenderer.capture(window))
                try ScreenshotRenderer.write(rep, to: dir.appendingPathComponent("\(name)-\(label).png"))
                window.orderOut(nil)
            }
        }
        try await shot("home", HomeView(), size: CGSize(width: 1040, height: 680))
        for pane in SettingsPane.allCases {
            let nav = SettingsNavigation()
            nav.selection = pane
            try await shot("settings-\(pane.rawValue)", SettingsView(navigation: nav), size: CGSize(width: 860, height: 620))
        }
        for doc in HelpDocument.allCases {
            try await shot("help-\(doc.rawValue)", HelpDocumentView(document: doc), size: CGSize(width: 760, height: 640))
        }
        let settings = AppSettings(defaults: UserDefaults(suiteName: "SoniqueReview-\(UUID())") ?? .standard)
        let doc = try ScreenshotRenderer.demoDocument(settings: settings)
        try await shot("sheet-transcribe", ScreenshotRenderer.sheet(.transcribe, model: doc), size: CGSize(width: 500, height: 520))
    }
}
