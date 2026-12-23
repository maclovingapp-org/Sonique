import AppKit
import SwiftUI

/// A reusable controller for a single SwiftUI-hosted utility window.
@MainActor
open class HostingWindowController<Content: View>: NSWindowController {
    public init(title: String, size: NSSize, style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView], autosave: String, content: Content) {
        let hosting = NSHostingController(rootView: content)
        hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = style
        window.title = title
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(srgbRed: 0x1F / 255, green: 0x1F / 255, blue: 0x1F / 255, alpha: 1)
        window.setContentSize(size)
        window.center()
        window.setFrameAutosaveName(autosave)
        super.init(window: window)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { nil }

    public func show() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

@MainActor
public final class HomeWindowController: HostingWindowController<HomeView> {
    public init() {
        super.init(title: "Sonique", size: NSSize(width: 1040, height: 680), style: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], autosave: "SoniqueHome", content: HomeView())
        window?.titleVisibility = .hidden
        window?.minSize = NSSize(width: 820, height: 560)
    }
}

@MainActor
public final class SettingsWindowController: HostingWindowController<SettingsView> {
    private let navigation: SettingsNavigation

    public init() {
        let nav = SettingsNavigation()
        navigation = nav
        super.init(title: "Settings", size: NSSize(width: 860, height: 620), style: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   autosave: "SoniqueSettings", content: SettingsView(navigation: nav))
        window?.titleVisibility = .hidden
        window?.minSize = NSSize(width: 720, height: 480)
    }

    public func show(pane: SettingsPane?) {
        if let pane { navigation.selection = pane }
        show()
    }
}

/// The one Help window: a sidebar of documents and the selected one.
@MainActor
public final class HelpWindowController: HostingWindowController<HelpDocumentView> {
    private let navigation: HelpNavigation

    public init(document: HelpDocument = .welcome) {
        let nav = HelpNavigation(document)
        navigation = nav
        super.init(title: "Sonique Help", size: NSSize(width: 860, height: 640), style: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   autosave: "SoniqueHelp", content: HelpDocumentView(navigation: nav))
        window?.titleVisibility = .hidden
        window?.minSize = NSSize(width: 640, height: 440)
    }

    public func show(document: HelpDocument) {
        navigation.selection = document
        show()
    }
}

/// Keeps the app dark, with the high-contrast dark appearance when Increase Contrast is on.
@MainActor
public final class AppearanceController {
    public static let shared = AppearanceController()

    public func start() {
        apply()
        observe()
    }

    private func observe() {
        withObservationTracking {
            _ = AppSettings.shared.prefs.interface.theme
        } onChange: {
            Task { @MainActor in
                AppearanceController.shared.apply()
                AppearanceController.shared.observe()
            }
        }
    }

    func apply() {
        // Console Noir is always dark. High Contrast keeps the dark look with stronger edges.
        switch AppSettings.shared.prefs.interface.theme {
        case .highContrast: NSApp.appearance = NSAppearance(named: .accessibilityHighContrastDarkAqua)
        default: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
