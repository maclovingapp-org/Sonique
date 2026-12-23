import AppKit
import SwiftUI

/// The single window of a project document.
@MainActor
public final class ProjectWindowController: NSWindowController, NSWindowDelegate {
    public let model: DocumentModel
    private var escMonitor: Any?

    public init(model: DocumentModel) {
        self.model = model
        let hosting = NSHostingController(rootView: ProjectWindowView(model: model))
        hosting.sceneBridgingOptions = [.title]
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        window.setContentSize(NSSize(width: ConsoleMetrics.defaultWindow.width, height: ConsoleMetrics.defaultWindow.height))
        window.backgroundColor = NSColor(srgbRed: 0x1F / 255, green: 0x1F / 255, blue: 0x1F / 255, alpha: 1)
        window.contentMinSize = ConsoleMetrics.minimumWindow
        #if DEBUG
        // On-screen tests open project windows at a given size (-NoirWindowSize 880x600).
        if let spec = UserDefaults.standard.string(forKey: "NoirWindowSize") {
            let parts = spec.split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 { window.setContentSize(NSSize(width: parts[0], height: parts[1])) }
        }
        #endif
        window.isRestorable = true
        window.tabbingMode = .automatic
        window.collectionBehavior.insert(.fullScreenPrimary)
        super.init(window: window)
        window.delegate = self
        shouldCascadeWindows = true
        #if DEBUG
        if UserDefaults.standard.string(forKey: "NoirWindowSize") == nil { window.setFrameAutosaveName("SoniqueProject") }
        #else
        window.setFrameAutosaveName("SoniqueProject")
        #endif
        // Esc from anywhere in the window closes an open drawer, else returns to selecting and leaves the volume-curve mode (§1.4, T-13).
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.keyCode == 53, e.window === self.window else { return e }
            if let r = self.window?.firstResponder, r is NSText || r is NSTextField { return e }
            // An open drawer closes first, keeping its tabs (P-06, P-07).
            if self.model.panels.collapseDrawers() { return nil }
            guard self.model.timeline.tool != .selection || self.model.timeline.showEnvelopes else { return e }
            self.model.timeline.tool = .selection
            self.model.timeline.showEnvelopes = false
            return nil
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    public func windowDidBecomeKey(_ notification: Notification) {
        model.windowDidBecomeKey()
    }

    public func windowWillClose(_ notification: Notification) {
        model.removeShareFolders()
        if let m = escMonitor { NSEvent.removeMonitor(m) }
        escMonitor = nil
        model.windowWillClose()
    }
}
