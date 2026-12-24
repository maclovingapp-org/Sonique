import Foundation
import Observation
import os

/// What changed, so observers (engine, renderer) can react minimally.
public struct ProjectChange: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    /// Audio content or mix parameters changed — rebuild the engine snapshot.
    public static let audio = ProjectChange(rawValue: 1)
    /// Only layout/view state changed.
    public static let view = ProjectChange(rawValue: 2)
    public static let selection = ProjectChange(rawValue: 4)
    /// The document should be marked edited.
    public static let document = ProjectChange(rawValue: 8)
    public static let all: ProjectChange = [.audio, .view, .selection, .document]
}

/// The single owner of a document's mutable model. All edits go through here so they are
/// undoable, observable, and published to the audio engine.
@MainActor
@Observable
public final class ProjectStore {
    public private(set) var project: Project
    public var selection: Selection {
        didSet { if selection != oldValue { notify(.selection) } }
    }
    public private(set) var history: UndoHistory
    public let blocks: BlockStore
    /// Increments on every model change; cheap for SwiftUI to observe.
    public private(set) var revision = 0
    /// True while a live gesture (drag) is modifying the project without undo.
    public private(set) var isPreviewing = false

    @ObservationIgnored public var onChange: ((ProjectChange) -> Void)?
    @ObservationIgnored private static let log = Logger(subsystem: "com.macloving.sonique", category: "ProjectStore")

    public init(project: Project, blocks: BlockStore, history: UndoHistory? = nil) {
        self.project = project
        self.blocks = blocks
        let h = history ?? UndoHistory(initial: project)
        self.history = h
        selection = h.currentEntry.selection
    }

    private func notify(_ change: ProjectChange) {
        revision &+= 1
        onChange?(change)
    }

    // MARK: Undoable edits

    /// Applies an undoable edit named `name` (shown as "Undo <name>").
    /// If `body` throws, the project is left unchanged.
    @discardableResult
    public func perform<T>(_ name: String, coalesce: Bool = false, _ body: (inout Project, inout Selection) throws -> T) rethrows -> T {
        var p = project
        var s = selection
        let result = try body(&p, &s)
        guard p != project || s != selection else { return result }
        let audioChanged = p.tracks != project.tracks || p.masterEffects != project.masterEffects || p.masterGainDB != project.masterGainDB || p.sampleRate != project.sampleRate || p.masterEffectsBypassed != project.masterEffectsBypassed
        project = p
        selection = s
        history.push(name, project: p, selection: s, coalesce: coalesce)
        isPreviewing = false
        notify(audioChanged ? .all : [.view, .selection, .document])
        return result
    }

    /// Live update during a gesture; not recorded until `commitPreview`.
    public func preview(_ body: (inout Project, inout Selection) -> Void) {
        var p = project
        var s = selection
        body(&p, &s)
        isPreviewing = true
        project = p
        selection = s
        notify([.audio, .view])
    }

    /// Records the previewed state as one undo level.
    public func commitPreview(_ name: String) {
        guard isPreviewing else { return }
        isPreviewing = false
        if project != history.currentEntry.project {
            history.push(name, project: project, selection: selection)
            notify(.all)
        }
    }

    /// Reverts a gesture preview.
    public func cancelPreview() {
        guard isPreviewing else { return }
        isPreviewing = false
        project = history.currentEntry.project
        notify(.all)
    }

    /// A change that should not create an undo level (mute/solo/arm, view state, zoom).
    /// It is folded into the current undo entry so undo does not revert it.
    public func updateWithoutUndo(marksDocument: Bool = true, _ body: (inout Project) -> Void) {
        var p = project
        body(&p)
        guard p != project else { return }
        let audioChanged = p.tracks != project.tracks || p.masterEffects != project.masterEffects
        project = p
        if isPreviewing {
            // A drag or import is showing an unrecorded state. Folding that into the history would make the
            // gesture impossible to undo or cancel, so the recorded state gets just this change.
            let entry = history.currentEntry
            var recorded = entry.project
            body(&recorded)
            history.amendCurrent(project: recorded, selection: entry.selection)
        } else {
            history.amendCurrent(project: p, selection: selection)
        }
        var change: ProjectChange = [.view]
        if audioChanged { change.insert(.audio) }
        if marksDocument { change.insert(.document) }
        notify(change)
    }

    /// Updates only persisted view state (zoom/scroll) — never marks the document edited.
    public func updateViewState(_ body: (inout ProjectViewState) -> Void) {
        var v = project.viewState
        body(&v)
        guard v != project.viewState else { return }
        project.viewState = v
        revision &+= 1
    }

    // MARK: Undo / redo

    public var canUndo: Bool { history.canUndo }
    public var canRedo: Bool { history.canRedo }
    public var undoName: String? { history.undoName }
    public var redoName: String? { history.redoName }

    public func undo() {
        guard let e = history.undo() else { return }
        restore(e)
    }

    public func redo() {
        guard let e = history.redo() else { return }
        restore(e)
    }

    /// Jumps to a History panel state.
    public func jump(toHistoryIndex i: Int) {
        guard let e = history.jump(to: i) else { return }
        restore(e)
    }

    private func restore(_ e: UndoEntry) {
        let view = project.viewState
        project = e.project
        project.viewState = view
        selection = e.selection
        notify(.all)
    }

    /// Discards undo levels before the current one and garbage-collects unreachable blocks.
    @discardableResult
    public func discardUndoHistory(keeping keep: Int = 0) -> Int64 {
        history.discardOlderLevels(keeping: keep)
        let freed = blocks.collectGarbage(reachable: history.reachableBlocks)
        notify(.document)
        return freed
    }

    /// Replaces the history wholesale (document load).
    public func replaceHistory(_ h: UndoHistory) {
        history = h
    }

    /// Estimated disk bytes introduced by each history entry.
    public func historySizes() -> [Int64] {
        history.introducedBlocks().map { blocks.diskSize(of: $0) }
    }
}
