import AppKit
import SoniqueCore
import SwiftUI
import Testing
@testable import SoniqueUI

/// Presses controls through accessibility, as VoiceOver does, in an offscreen window and checks what happens.
@MainActor
@Suite(.serialized) struct ControlInteractionTests {
    /// The project window of a demo document, offscreen, with its accessibility elements.
    private func open(_ panels: [PanelKind]) async throws -> (DocumentModel, NSWindow) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        let doc = try ScreenshotRenderer.demoDocument(settings: AppSettings(defaults: UserDefaults(suiteName: "SoniqueCI-\(UUID())") ?? .standard))
        for p in panels { doc.panels.show(p) }
        let w = ScreenshotRenderer.makeWindow(size: ConsoleMetrics.defaultWindow, appearance: .darkAqua)
        let host = NSHostingController(rootView: ProjectWindowView(model: doc))
        host.sizingOptions = []
        w.contentViewController = host
        w.setContentSize(ConsoleMetrics.defaultWindow)
        ScreenshotRenderer.settle(w, seconds: 0.8)
        try await Task.sleep(for: .milliseconds(300))
        return (doc, w)
    }

    private func find(in root: Any, _ match: (_ label: String, _ id: String) -> Bool) -> NSObject? {
        var seen = Set<ObjectIdentifier>()
        func visit(_ any: Any, _ depth: Int) -> NSObject? {
            guard depth < 80, let o = any as? NSObject, seen.insert(ObjectIdentifier(o)).inserted else { return nil }
            let label = AccessibilityTreeTests.attr(o, "accessibilityLabel") as? String ?? ""
            let id = AccessibilityTreeTests.attr(o, "accessibilityIdentifier") as? String ?? ""
            if match(label, id) { return o }
            for c in (AccessibilityTreeTests.attr(o, "accessibilityChildren") as? [Any]) ?? [] {
                if let hit = visit(c, depth + 1) { return hit }
            }
            return nil
        }
        return visit(root, 0)
    }

    /// SwiftUI's nodes answer the accessibility selectors without declaring `NSAccessibilityProtocol`.
    private func press(_ o: NSObject) {
        let selector = #selector(NSAccessibilityProtocol.accessibilityPerformPress)
        if o.responds(to: selector) { o.perform(selector) }
    }

    private func perform(_ name: String, on o: NSObject) -> Bool {
        let actions = AccessibilityTreeTests.attr(o, "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []
        guard let action = actions.first(where: { $0.name == name }) else { return false }
        if let handler = action.handler { return handler() }
        guard let target = action.target as? NSObject, let selector = action.selector else { return false }
        target.perform(selector, with: action)
        return true
    }

    @Test func pressingAKeyWorks() async throws {
        let (doc, w) = try await open([])
        defer { w.orderOut(nil) }
        let was = doc.project.isLooping
        press(try #require(find(in: w) { $1 == "deck.loop" }))
        #expect(doc.project.isLooping != was)
    }

    @Test func pressingTheMetronomeKeySwitchesTheClick() async throws {
        let (doc, w) = try await open([])
        defer { w.orderOut(nil) }
        doc.settings.prefs.recording.metronome = false
        press(try #require(find(in: w) { $1 == "deck.metronome" }))
        #expect(doc.settings.prefs.recording.metronome)
        ScreenshotRenderer.settle(w, seconds: 0.2)
        press(try #require(find(in: w) { $1 == "deck.metronome" }))
        #expect(!doc.settings.prefs.recording.metronome)
    }

    @Test func pressingTheProjectNameRenamesIt() async throws {
        let (doc, w) = try await open([])
        defer { w.orderOut(nil) }
        // An unsaved project opens the Save panel instead.
        doc.fileURL = URL(filePath: "/tmp/Probe.sonique")
        ScreenshotRenderer.settle(w, seconds: 0.2)
        press(try #require(find(in: w) { $1 == "title.name" }))
        #expect(doc.isRenaming)
    }

    @Test func pressingAHistoryStepGoesBackToIt() async throws {
        let (doc, w) = try await open([.history])
        defer { w.orderOut(nil) }
        doc.edit("Probe Step") { p, _ in p.masterGainDB = -3 }
        doc.edit("Probe Later") { p, _ in p.masterGainDB = -6 }
        ScreenshotRenderer.settle(w, seconds: 0.4)
        press(try #require(find(in: w) { l, _ in l.contains("Probe Step") }))
        #expect(doc.project.masterGainDB == -3)
    }

    @Test func tracksCanBeSelectedFromTheirHeaderAndTheMixer() async throws {
        let (doc, w) = try await open([.mixer])
        defer { w.orderOut(nil) }
        let voice = try #require(doc.project.tracks.first { $0.name == "Voice" })
        let music = try #require(doc.project.tracks.first { $0.name == "Music" })
        let header = try #require(find(in: w) { l, _ in l.hasPrefix("Voice, ") && l.hasSuffix("audio track") })
        #expect(perform("Select Track", on: header))
        #expect(doc.selection.trackIDs == [voice.id])
        let strip = try #require(find(in: w) { l, _ in l == "Music channel" })
        #expect(perform("Select Track", on: strip))
        #expect(doc.selection.trackIDs == [music.id])
    }
}
