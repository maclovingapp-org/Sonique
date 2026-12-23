import AppKit
import Foundation
import SoniqueCore
import Testing
@testable import SoniqueUI

/// Phase 9: the four feedback questions (§1.11) over every command in the registry.
@MainActor
@Suite(.serialized) struct WholeAppPassTests {
    /// Question 4: a command that can't run says why, in every surface (menus, keys, Search).
    @Test func everyUnavailableCommandSaysWhy() throws {
        let blocks = try BlockStore.temporary()
        let empty = DocumentModel(store: ProjectStore(project: Project(sampleRate: 48_000, tracks: []), blocks: blocks),
                                  settings: AppSettings(defaults: UserDefaults(suiteName: "Pass-\(UUID())") ?? .standard), startEngine: false)
        let withAudio = try UIFixtures.document()
        withAudio.select { _, s in s.setCursor(0.5); s.trackIDs = [] }
        var silent: [String] = []
        for doc in [empty, withAudio] {
            let ctx = CommandContext(document: doc, app: AppController.shared)
            for c in CommandRegistry.shared.visible {
                let a = c.availability(ctx)
                if !a.isEnabled && ((a.reason ?? "").isEmpty || a.reason == "Not available right now") { silent.append(c.id.rawValue) }
            }
        }
        #expect(silent.isEmpty, "disabled without a reason: \(Set(silent).sorted())")
    }

    /// FADE IN and FADE OUT act at once, so like TRIM they need a dragged range over unlocked audio: without
    /// one they are unavailable with the reason on every surface the registry draws (§1.2, C-06).
    @Test func fadesNeedARangeOverAudio() throws {
        let d = try UIFixtures.document()
        let track = d.project.tracks[0].id
        let ctx = CommandContext(document: d, app: AppController.shared)
        let ids: [CommandID] = ["fx.sonique.fadeIn", "fx.sonique.fadeOut"]
        d.select { _, s in s.setCursor(0.5); s.trackIDs = [track] }
        for id in ids {
            let a = try #require(CommandRegistry.shared.command(id)).availability(ctx)
            #expect(!a.isEnabled && a.reason == "Choose Range and drag across the audio first", "\(id): \(a)")
            #expect(CommandPresentation(id, document: d)?.isEnabled == false)
        }
        d.select { _, s in s.setRange(0.5, 1); s.trackIDs = [track] }
        for id in ids { #expect(try #require(CommandRegistry.shared.command(id)).availability(ctx).isEnabled, "\(id) with audio selected") }
        // A range over locked audio says so.
        d.setTrackFlag(track) { $0.isLocked = true }
        let locked = try #require(CommandRegistry.shared.command("fx.sonique.fadeOut")).availability(ctx)
        #expect(!locked.isEnabled && locked.reason?.contains("locked") == true)
        // Effects with a sheet stay available without a range: the sheet says what they apply to.
        d.setTrackFlag(track) { $0.isLocked = false }
        d.select { _, s in s.setCursor(0.5) }
        #expect(try #require(CommandRegistry.shared.command("fx.sonique.compressor")).availability(ctx).isEnabled)
    }
}
