import AppKit
import SoniqueCore
import SwiftUI
import Testing
@testable import SoniqueUI

/// Review the actual SwiftUI views offscreen without activating Sonique or opening audio devices.
@MainActor
@Suite(.serialized) struct WorkflowSnapshotTests {
    @Test(.enabled(if: NoirSnapshotTests.dir != nil)) func workflows() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let dir = try #require(NoirSnapshotTests.dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let doc = try UIFixtures.document(seconds: 12)
        doc.displayName = "Voice-over"
        doc.select { p, s in s.trackIDs = [p.tracks[0].id]; s.setRange(2, 5) }

        func shot<V: View>(_ name: String, _ view: V, size: CGSize) async throws {
            let window = ScreenshotRenderer.makeWindow(size: size, appearance: .darkAqua)
            window.contentView = NSHostingView(rootView: view.noirScreen().frame(width: size.width, height: size.height))
            ScreenshotRenderer.settle(window, seconds: 0.3)
            try await Task.sleep(for: .milliseconds(200))
            try ScreenshotRenderer.write(try #require(ScreenshotRenderer.capture(window)), to: dir.appending(path: name + ".png"))
            window.orderOut(nil)
            window.contentView = nil
        }

        try await shot("workflow-export", ExportSheet(model: doc, scope: .selection).environment(\.noirSheetMaxHeight, 640), size: CGSize(width: 560, height: 640))
        try await shot("workflow-effects", EffectPicker(model: doc, dismiss: {}), size: CGSize(width: 380, height: 560))
        try await shot("workflow-audio-setup", AudioSetupPopover(model: doc), size: CGSize(width: 400, height: 600))
        try await shot("workflow-home", HomeView(), size: CGSize(width: 880, height: 600))
        try await shot("workflow-fade-preview", DocumentSheetHost(model: doc, sheet: .effect(id: "sonique.fadeIn", mode: .apply)), size: CGSize(width: 720, height: 560))
        for size in [ConsoleMetrics.minimumWindow, ConsoleMetrics.defaultWindow] {
            let empty = ProjectTemplate.voiceOver.makeProject(settings: doc.settings.prefs)
            let d = DocumentModel(store: ProjectStore(project: empty, blocks: doc.store.blocks), settings: doc.settings, startEngine: false)
            try ScreenshotRenderer.write(try #require(await ScreenshotRenderer.projectWindow(model: d, size: size, appearance: .darkAqua)),
                to: dir.appending(path: "workflow-empty-template-\(Int(size.width)).png"))
        }
    }
}
