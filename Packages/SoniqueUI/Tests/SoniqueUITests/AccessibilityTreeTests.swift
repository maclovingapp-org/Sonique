import AppKit
import SoniqueCore
import SwiftUI
import Testing
@testable import SoniqueUI

/// Walks the accessibility trees of offscreen windows (BUILD_PROMPT §13.4): no button without a label,
/// no switch or checkbox without a value, nothing labelled "Switch". Nothing is shown on screen.
@MainActor
@Suite(.serialized) struct AccessibilityTreeTests {
    struct Element { let role: String; let label: String; let value: String; let path: String }

    private func settings() -> AppSettings {
        AppSettings(defaults: UserDefaults(suiteName: "SoniqueAX-\(UUID())") ?? .standard)
    }

    /// Reads an accessibility attribute from an AppKit element or a SwiftUI accessibility node.
    static func attr(_ o: NSObject, _ key: String) -> Any? {
        guard o.responds(to: Selector((key))) else { return nil }
        return o.value(forKey: key)
    }

    static func walk(_ root: Any, depth: Int = 0, path: String = "", into out: inout [Element], seen: inout Set<ObjectIdentifier>) {
        guard depth < 80, let o = root as? NSObject else { return }
        let id = ObjectIdentifier(o)
        guard !seen.contains(id) else { return }
        seen.insert(id)
        let role = (attr(o, "accessibilityRole") as? String) ?? (attr(o, "accessibilityRole") as? NSAccessibility.Role)?.rawValue ?? ""
        func text(_ v: Any?) -> String? { (v as? String) ?? (v as? NSAttributedString)?.string }
        let label = [text(attr(o, "accessibilityLabel")), text(attr(o, "accessibilityTitle"))].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let value = attr(o, "accessibilityValue").map { "\($0)" } ?? ""
        let here = path + "/" + (label.isEmpty ? role : label)
        if !role.isEmpty { out.append(Element(role: role, label: label, value: value, path: here)) }
        let kids = ((attr(o, "accessibilityChildren") as? [Any]) ?? []) + ((attr(o, "accessibilityChildrenInNavigationOrder") as? [Any]) ?? [])
        for child in kids { walk(child, depth: depth + 1, path: here, into: &out, seen: &seen) }
    }

    private func elements(of view: some View, size: CGSize) async throws -> [Element] {
        // Makes SwiftUI vend its accessibility tree without an assistive client attached.
        NSApp.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        let window = ScreenshotRenderer.makeWindow(size: size, appearance: .darkAqua)
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(size)
        ScreenshotRenderer.settle(window, seconds: 0.8)
        try await Task.sleep(for: .milliseconds(300))
        var out: [Element] = []
        var seen = Set<ObjectIdentifier>()
        Self.walk(window, into: &out, seen: &seen)
        window.orderOut(nil)
        window.contentViewController = nil
        return out
    }

    private func check(_ els: [Element], _ what: String) {
        #expect(!els.isEmpty, "no accessibility elements found in \(what)")
        let buttons = els.filter { $0.role == NSAccessibility.Role.button.rawValue || $0.role == NSAccessibility.Role.popUpButton.rawValue || $0.role == NSAccessibility.Role.menuButton.rawValue }
        // The window's own close, minimise and zoom buttons are AppKit's, not ours.
        // AppKit's scroll-bar arrows are not ours either.
        for b in buttons where b.label.trimmingCharacters(in: .whitespaces).isEmpty && b.path != "/AXWindow/AXButton" && !b.path.contains("AXScrollBar") {
            Issue.record("unlabelled \(b.role) in \(what): \(b.path)")
        }
        for s in els where s.role == NSAccessibility.Role.checkBox.rawValue || s.role == "AXSwitch" {
            if s.value.isEmpty { Issue.record("switch without a value in \(what): \(s.path)") }
            if s.label.trimmingCharacters(in: .whitespaces).isEmpty { Issue.record("switch without a label in \(what): \(s.path)") }
        }
        for e in els where e.label == "Switch" { Issue.record("element labelled “Switch” in \(what): \(e.path)") }
    }

    @Test func editorWindow() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let all: [[PanelKind]] = [[], [.effectsRack, .mixer], [.inspector, .history], [.labels, .analysis], [.loudness, .scriptConsole], [.macros, .playAtSpeed], [.contrast, .plotSpectrum], [.noiseProfile, .karaoke], [.meters]]
        for panels in ProcessInfo.processInfo.environment["SONIQUE_AX_DECK_ONLY"] != nil ? [[]] : all {
            let doc = try ScreenshotRenderer.demoDocument(settings: settings())
            doc.select { _, s in s.setRange(31.2, 38.6) }
            for p in panels { doc.panels.show(p) }
            let els = try await elements(of: ProjectWindowView(model: doc), size: ConsoleMetrics.defaultWindow)
            check(els, "editor with \(panels.map(\.rawValue))")
            if panels.isEmpty {
                #expect(els.contains { $0.label == "Transport" }, "Transport controls must remain reachable")
                let names = ["Play", "Record", "Loop", "Master", "Clips", "Range", "Split tool", "Effects", "Undo", "Redo", "Mixer", "Track Effects", "Inspector", "Timeline selection start", "Timeline selection end", "Expand transport"]
                let missing = names.filter { name in !els.contains { $0.label.lowercased().hasPrefix(name.lowercased()) } }
                #expect(missing.isEmpty, "\(missing) not reachable")
                // The transport is in the title bar, the output level and master volume in the bottom bar.
                func first(_ label: String, in group: String) -> Int? {
                    els.firstIndex { $0.label.lowercased() == label.lowercased() && $0.path.contains(group) }
                }
                let order = ["Play", "Record", "Loop", "Playhead"].map { first($0, in: "Transport") }
                    + ["Output level", "Master"].map { first($0, in: "Panels and output") }
                let found = order.compactMap { $0 }
                #expect(found.count == order.count, "Transport elements found: \(order)")
                #expect(found == found.sorted(), "Transport order \(order)")

            }
        }
    }

    @Test func sheets() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let doc = try ScreenshotRenderer.demoDocument(settings: settings())
        doc.select { _, s in s.setRange(31.2, 38.6) }
        for (name, sheet) in LayoutFitTests.allSheets() {
            let els = try await elements(of: DocumentSheetHost(model: doc, sheet: sheet).noirScreen(), size: CGSize(width: 720, height: 640))
            check(els, "sheet \(name)")
        }
    }

    @Test func exportChoicesRemainAccessible() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let doc = try ScreenshotRenderer.demoDocument(settings: settings())
        let els = try await elements(of: ExportSheet(model: doc, scope: .project).noirScreen(), size: CGSize(width: 720, height: 680))
        for name in ["Audio", "Save as"] {
            #expect(els.contains {
                $0.label == name && ["AXMenuButton", "AXPopUpButton"].contains($0.role)
            }, "The \(name) choice must expose an actionable menu, not just static text")
        }
    }

    @Test func controlGallery() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let els = try await elements(of: ControlGallery(), size: CGSize(width: 1100, height: 900))
        check(els, "control gallery")
        // Switches read their label and state.
        #expect(els.contains { $0.label == "Show Home when Sonique opens" && !$0.value.isEmpty })
    }

    @Test func popupExposesOneNamedControlAndSelectedValue() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let els = try await elements(of: NoirPicker("Input device", selection: .constant("built-in")) {
            Text("USB Microphone").tag("usb")
            Text("MacBook Pro Microphone").tag("built-in")
        }, size: CGSize(width: 440, height: 120))
        let controls = els.filter { ["AXMenuButton", "AXPopUpButton"].contains($0.role) }
        #expect(controls.count == 1)
        #expect(controls.first?.label == "Input device")
        #expect(controls.first?.value == "MacBook Pro Microphone")
    }
}
