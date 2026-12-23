import AppKit
import SwiftUI
import Testing
@testable import SoniqueUI

/// Offscreen PNGs of Home, every Settings pane, Help and the command palette for design review.
/// Runs only with NOIR_SNAPSHOT_DIR set. Nothing is shown on screen and focus is never taken.
@MainActor
@Suite(.serialized) struct NoirScreensSnapshotTests {
    nonisolated static var dir: URL? {
        ProcessInfo.processInfo.environment["NOIR_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private func shot<V: View>(_ name: String, _ view: V, size: CGSize) async throws {
        let dir = try #require(Self.dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let window = ScreenshotRenderer.makeWindow(size: size, appearance: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        ScreenshotRenderer.settle(window, seconds: 0.5)
        try await Task.sleep(for: .milliseconds(400))
        ScreenshotRenderer.settle(window, seconds: 0.2)
        try ScreenshotRenderer.write(try #require(ScreenshotRenderer.capture(window)), to: dir.appendingPathComponent("\(name).png"))
        window.orderOut(nil)
    }

    @Test(.enabled(if: dir != nil)) func homeSettingsHelpPalette() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try await shot("screen-home-1040x0680", HomeView(), size: CGSize(width: 1040, height: 680))
        try await shot("screen-home-0820x0560", HomeView(), size: CGSize(width: 820, height: 560))
        for pane in SettingsPane.allCases {
            for size in [CGSize(width: 860, height: 620), CGSize(width: 720, height: 480)] {
                let nav = SettingsNavigation()
                nav.selection = pane
                try await shot("screen-settings-\(pane.rawValue)-\(Int(size.width))", SettingsView(navigation: nav), size: size)
            }
        }
        for doc in HelpDocument.allCases {
            try await shot("screen-help-\(doc.rawValue)", HelpDocumentView(document: doc), size: CGSize(width: 860, height: 640))
        }
        let palette = CommandPaletteModel()
        try await shot("screen-palette-empty", CommandPaletteView(model: palette).background(Noir.body), size: CommandPaletteController.panelSize)
        palette.query = "fade"
        try await shot("screen-palette-query", CommandPaletteView(model: palette).background(Noir.body), size: CommandPaletteController.panelSize)
    }
}
