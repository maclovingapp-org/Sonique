import AppKit
import SwiftUI

/// A saved panel layout: which panels are open and where, and the track header width. Applying one changes
/// the front window only and nothing else (UX rebuild §1.4, C-28, P-54). Saved by 1.1.1 as "workspaces";
/// the extra keys they stored (density, meters, toolbar) are ignored.
public struct Workspace: Codable, Hashable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var panels: PanelLayout
    public var headerWidth: Double

    public static func make(_ name: String, panels: [PanelKind], trailing: PanelKind = .inspector, bottom: PanelKind = .mixer, header: Double = 244) -> Workspace {
        var p = PanelLayout()
        p.visible = Set(panels)
        p.trailingSelection = trailing
        p.bottomSelection = bottom
        return Workspace(name: name, panels: p, headerWidth: header)
    }

    /// Built-in layouts with their command numbers (`view.workspace.N`; 2 was "Classic" and is gone).
    public static let numbered: [(number: Int, layout: Workspace)] = [
        (1, .make("Default", panels: [])),
        (3, .make("Music", panels: [.mixer, .effectsRack], trailing: .effectsRack, bottom: .mixer)),
        (4, .make("Podcast", panels: [.labels, .loudness], trailing: .labels)),
        (5, .make("Restoration", panels: [.analysis, .inspector, .history], trailing: .history, bottom: .analysis)),
    ]

    public static var builtIns: [Workspace] { numbered.map(\.layout) }
}

/// Applies, saves and lists layouts.
@MainActor
@Observable
public final class WorkspaceManager {
    public static let shared = WorkspaceManager()
    private static let key = "SoniqueCustomWorkspaces"
    public private(set) var custom: [Workspace] = []

    init() {
        if let d = UserDefaults.standard.data(forKey: WorkspaceManager.key), let w = try? JSONDecoder().decode([Workspace].self, from: d) {
            custom = w
        }
    }

    public var all: [Workspace] { Workspace.builtIns + custom }

    /// Applies a layout to the front project only.
    public func apply(_ w: Workspace, to doc: DocumentModel?) {
        guard let d = doc else { return }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduce ? .easeInOut(duration: 0.2) : Motion.panel) {
            d.panels = w.panels
            d.timeline.headerWidth = w.headerWidth
        }
        d.hints.show("Layout: \(w.name)")
    }

    public func save(_ w: Workspace) {
        custom.removeAll { $0.name == w.name }
        custom.append(w)
        persist()
    }

    public func delete(named name: String) {
        custom.removeAll { $0.name == name }
        persist()
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(custom) { UserDefaults.standard.set(d, forKey: WorkspaceManager.key) }
    }

    /// Captures the front project's panels under a name the user types (A-38: an empty or built-in name
    /// can't be saved).
    public func promptSave(from doc: DocumentModel?) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Save Layout")
        alert.informativeText = String(localized: "Name this arrangement of panels.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = String(localized: "Layout name")
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            doc?.toast("Type a name to save the layout.", style: .warning)
            return
        }
        if Workspace.builtIns.contains(where: { $0.name == name }) {
            doc?.toast("“\(name)” is a built-in layout. Choose another name.", style: .warning)
            return
        }
        save(Workspace(name: name, panels: doc?.panels ?? PanelLayout(), headerWidth: doc?.timeline.headerWidth ?? 244))
        doc?.hints.show("Saved layout “\(name)”")
    }
}
