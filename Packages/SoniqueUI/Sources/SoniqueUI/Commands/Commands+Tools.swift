import AppKit
import SoniqueCore

extension CommandRegistry {
    func registerToolsCommands() {
        for tool in EditTool.allCases {
            doc(CommandID("tools.tool.\(tool.rawValue)"), tool.title, "Edit ▸ Advanced ▸ Pointer Tool", image: tool.systemImage, help: tool.instruction, checked: { $0.timeline.tool == tool }) { $0.timeline.tool = tool }
        }
        app("tools.commandPalette", "Search Commands…", "Help", image: "magnifyingglass") { ctx in CommandPaletteController.shared.toggle(for: ctx.document) }
        doc("tools.macros", "Macros", "File ▸ Automation", image: "list.bullet.rectangle") { $0.panels.show(.macros) }
        doc("tools.scriptConsole", "Script Console", "File ▸ Automation", image: "chevron.left.forwardslash.chevron.right") { $0.panels.show(.scriptConsole) }
        doc("tools.runScript", "Run Script File…", "File ▸ Automation") { $0.runScriptFromPanel() }
        doc("tools.screenshot", "Screenshot Window…", "File ▸ Advanced", image: "camera.viewfinder") { $0.captureScreenshot() }
        doc("tools.gainStaging", "Volume Check…", "Effects", image: "dial.medium") { d in d.openEffect(id: "sonique.gainStaging") }
    }

    func registerHelpCommands() {
        let c = "Help"
        app("app.settings", "Settings…", "Sonique", image: "gearshape") { $0.app.host?.showSettings(pane: nil) }
        app("help.welcome", "Show Welcome Screens", c) { $0.app.host?.showOnboarding() }
        // Quick Start always runs in the demo, never with its script on your own audio (A-11).
        app("help.quickStart", "Quick Start", c, image: "graduationcap") { ctx in QuickStart.openDemo(host: ctx.app.host) }
        app("help.quickStartNew", "Open the Demo Project", c) { ctx in QuickStart.openDemo(host: ctx.app.host) }
        app("help.helpWindow", "Sonique Help", c, image: "questionmark.circle") { $0.app.host?.showHelpDocument(.welcome) }
        app("help.formats", "Formats Sonique Opens", c) { $0.app.host?.showHelpDocument(.formats) }
        app("help.shortcuts", "Keyboard Shortcuts", c, image: "keyboard") { $0.app.host?.showHelpDocument(.shortcuts) }
        app("help.permissions", "Permissions and Security", c, image: "lock.shield") { $0.app.host?.showHelpDocument(.permissions) }
        app("help.scripting", "Scripting Reference", c, image: "book") { $0.app.host?.showHelpDocument(.scripting) }
        app("help.releaseNotes", "Release Notes", c) { $0.app.host?.showHelpDocument(.releaseNotes) }
        app("help.acknowledgements", "Acknowledgements", c) { $0.app.host?.showHelpDocument(.acknowledgements) }
        app("help.reportProblem", "Save a Diagnostics Report…", c, image: "ladybug") { _ in Diagnostics.createBundle() }
        app("help.about", "About Sonique", c) { $0.app.host?.showAbout() }
        app("help.checkUpdates", "Check for Updates…", c) { $0.app.host?.checkForUpdates() }
    }
}
