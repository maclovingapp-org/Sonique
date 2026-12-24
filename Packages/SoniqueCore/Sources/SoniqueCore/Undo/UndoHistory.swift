import Foundation

/// One undoable state: a full (cheap, copy-on-write) snapshot of the project model.
/// Sample data is shared through immutable blocks, so snapshots cost only metadata.
public struct UndoEntry: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var date: Date
    public var project: Project
    public var selection: Selection

    public init(id: UUID = UUID(), name: String, date: Date = Date(), project: Project, selection: Selection) {
        self.id = id
        self.name = name
        self.date = date
        self.project = project
        self.selection = selection
    }
}

/// Linear unlimited undo/redo history with jump-to-state and level discarding.
public struct UndoHistory: Codable, Sendable, Hashable {
    public private(set) var entries: [UndoEntry]
    /// Index of the entry representing the current state.
    public private(set) var current: Int

    public init(initial project: Project, selection: Selection = Selection(), name: String = "Created project") {
        entries = [UndoEntry(name: name, project: project, selection: selection)]
        current = 0
    }

    private enum CodingKeys: String, CodingKey { case entries, current }

    /// A damaged history (no entries, or a current state outside them) fails to decode, so the project opens without it.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decode([UndoEntry].self, forKey: .entries)
        current = try c.decode(Int.self, forKey: .current)
        guard entries.indices.contains(current) else {
            throw DecodingError.dataCorruptedError(forKey: .current, in: c, debugDescription: "The undo history is damaged.")
        }
    }

    public var canUndo: Bool { current > 0 }
    public var canRedo: Bool { current < entries.count - 1 }
    public var undoName: String? { canUndo ? entries[current].name : nil }
    public var redoName: String? { canRedo ? entries[current + 1].name : nil }
    public var currentEntry: UndoEntry { entries[current] }

    /// Records a new state, discarding any redo states.
    /// - Parameter coalesce: replace the current entry if it has the same name and is < 1.5 s old.
    public mutating func push(_ name: String, project: Project, selection: Selection, coalesce: Bool = false) {
        if canRedo { entries.removeSubrange((current + 1)...) }
        if coalesce, current > 0, entries[current].name == name, Date().timeIntervalSince(entries[current].date) < 1.5 {
            entries[current].project = project
            entries[current].selection = selection
            entries[current].date = Date()
            return
        }
        entries.append(UndoEntry(name: name, project: project, selection: selection))
        current = entries.count - 1
    }

    /// Replaces the current entry's snapshot without adding a level (non-undoable changes).
    public mutating func amendCurrent(project: Project, selection: Selection) {
        entries[current].project = project
        entries[current].selection = selection
    }

    public mutating func undo() -> UndoEntry? {
        guard canUndo else { return nil }
        current -= 1
        return entries[current]
    }

    public mutating func redo() -> UndoEntry? {
        guard canRedo else { return nil }
        current += 1
        return entries[current]
    }

    public mutating func jump(to index: Int) -> UndoEntry? {
        guard entries.indices.contains(index) else { return nil }
        current = index
        return entries[current]
    }

    /// Discards the oldest levels, keeping `current` and everything after it
    /// plus `keep` levels before it. Frees their exclusively-owned blocks on the next GC.
    public mutating func discardOlderLevels(keeping keep: Int = 0) {
        let first = max(current - keep, 0)
        guard first > 0 else { return }
        entries.removeFirst(first)
        current -= first
    }

    /// Discards every redo state.
    public mutating func discardRedo() {
        if canRedo { entries.removeSubrange((current + 1)...) }
    }

    /// Blocks needed by any retained state.
    public var reachableBlocks: Set<BlockID> {
        entries.reduce(into: Set()) { $0.formUnion($1.project.blockIDs) }
    }

    /// Blocks first introduced by each entry (for the History panel's size column).
    public func introducedBlocks() -> [Set<BlockID>] {
        var seen = Set<BlockID>()
        var out = [Set<BlockID>]()
        for e in entries {
            let ids = e.project.blockIDs
            out.append(ids.subtracting(seen))
            seen.formUnion(ids)
        }
        return out
    }
}
