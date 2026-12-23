import Foundation
import Observation
import os

/// Errors from `MacroLibrary`.
public enum MacroLibraryError: Error, Sendable, Hashable, LocalizedError {
    case notFound(UUID)
    case emptyName
    case unsupportedFile(String)
    case shortcutInUse(shortcut: String, macro: String)

    public var errorDescription: String? {
        switch self {
        case .notFound: "The macro no longer exists."
        case .emptyName: "A macro needs a name."
        case let .unsupportedFile(ext): "“.\(ext)” files can't be imported as macros. Use a Sonique .json macro or an Audacity .txt macro."
        case let .shortcutInUse(s, m): "\(s) is already assigned to “\(m)”."
        }
    }
}

/// The user's macros, persisted as one JSON file per macro (Settings ▸ Macros, the Macro Manager,
/// the "Apply Macro" palette and the Command palette all read this).
///
/// Built-in macros are always present; editing one writes an override file with the built-in's id,
/// and `restoreBuiltIn` / `delete` on a built-in removes the override.
@MainActor @Observable public final class MacroLibrary {
    /// `~/Library/Application Support/Sonique/Macros` (inside the sandbox container).
    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Sonique/Macros", directoryHint: .isDirectory)
    }

    /// Where macro files live.
    public let directory: URL
    /// Built-ins first (in factory order), then user macros sorted by name.
    public private(set) var macros: [Macro] = []
    /// Files that failed to load on the last `reload()` (file name → reason).
    public private(set) var loadErrors: [String: String] = [:]

    @ObservationIgnored private let logger = Logger(subsystem: "com.macloving.sonique", category: "Macros")

    /// Opens (creating if needed) the library at `directory` and loads every macro in it.
    public init(directory: URL = MacroLibrary.defaultDirectory) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try reload()
    }

    /// Re-reads every `.json` file in `directory`.
    public func reload() throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == Macro.fileExtension }
        var overrides = [UUID: Macro]()
        var user = [Macro]()
        var errors = [String: String]()
        for file in files {
            do {
                let m = try Macro.decode(Data(contentsOf: file))
                if m.isBuiltIn { overrides[m.id] = m } else { user.append(m) }
            } catch {
                errors[file.lastPathComponent] = error.localizedDescription
                logger.error("Could not load macro \(file.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        let builtIns = BuiltInMacros.all.map { overrides[$0.id] ?? $0 }
        macros = builtIns + user.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        loadErrors = errors
    }

    // MARK: Queries

    public func macro(id: UUID) -> Macro? { macros.first { $0.id == id } }

    /// The macro registered for a `macro.<uuid>` command id.
    public func macro(commandID: String) -> Macro? {
        guard commandID.hasPrefix(CoreCommandID.macroPrefix),
              let id = UUID(uuidString: String(commandID.dropFirst(CoreCommandID.macroPrefix.count))) else { return nil }
        return macro(id: id)
    }

    /// The macro a keyboard shortcut is assigned to.
    public func macro(forShortcut shortcut: String) -> Macro? { macros.first { $0.shortcut == shortcut } }

    /// Whether a built-in macro has been modified.
    public func isModifiedBuiltIn(_ id: UUID) -> Bool {
        guard let factory = BuiltInMacros.factory(id: id), let current = macro(id: id) else { return false }
        return current != factory
    }

    /// Commands for the Command palette / scripts (`macro.<uuid>`); the app executes them with `MacroRunner`.
    public var commandInfos: [CommandInfo] {
        macros.map { CommandInfo(id: $0.commandID, name: $0.name, category: "Macros", help: $0.comment ?? "Runs the “\($0.name)” macro.") }
    }

    // MARK: Editing

    /// Adds a new macro (a fresh id is assigned if `macro.id` is taken) and returns it.
    @discardableResult public func add(_ macro: Macro) throws -> Macro {
        var m = macro
        m.name = m.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !m.name.isEmpty else { throw MacroLibraryError.emptyName }
        if self.macro(id: m.id) != nil { m.id = UUID() }
        try checkShortcut(m.shortcut, excluding: m.id)
        try write(m)
        return m
    }

    /// Creates an empty macro with a unique name.
    @discardableResult public func create(name: String = "New Macro") throws -> Macro {
        try add(Macro(name: uniqueName(name)))
    }

    /// Replaces a macro (matched by id) with `macro`.
    public func update(_ macro: Macro) throws {
        guard self.macro(id: macro.id) != nil else { throw MacroLibraryError.notFound(macro.id) }
        guard !macro.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MacroLibraryError.emptyName }
        try checkShortcut(macro.shortcut, excluding: macro.id)
        try write(macro)
    }

    /// Deletes a user macro, or restores a built-in to its factory version.
    public func delete(id: UUID) throws {
        guard macro(id: id) != nil else { throw MacroLibraryError.notFound(id) }
        let file = fileURL(for: id)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        try reload()
    }

    /// Restores a built-in macro to its factory steps (keeps nothing of the override).
    public func restoreBuiltIn(id: UUID) throws {
        guard BuiltInMacros.ids.contains(id) else { throw MacroLibraryError.notFound(id) }
        try delete(id: id)
    }

    /// Copies a macro under a new name ("Name copy", "Name copy 2"…) without its shortcut.
    @discardableResult public func duplicate(id: UUID) throws -> Macro {
        guard let original = macro(id: id) else { throw MacroLibraryError.notFound(id) }
        var copy = original
        copy.id = UUID()
        copy.name = uniqueName(original.name + " copy")
        copy.shortcut = nil
        copy.steps = original.steps.map { var s = $0; s.id = UUID(); return s }
        return try add(copy)
    }

    public func rename(id: UUID, to name: String) throws {
        guard var m = macro(id: id) else { throw MacroLibraryError.notFound(id) }
        m.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try update(m)
    }

    /// Assigns (or clears with `nil`) a macro's keyboard shortcut; throws if another macro uses it.
    public func setShortcut(id: UUID, _ shortcut: String?) throws {
        guard var m = macro(id: id) else { throw MacroLibraryError.notFound(id) }
        m.shortcut = (shortcut?.isEmpty ?? true) ? nil : shortcut
        try update(m)
    }

    /// Reorders steps (List `onMove` semantics).
    public func moveSteps(in id: UUID, fromOffsets source: IndexSet, toOffset destination: Int) throws {
        guard var m = macro(id: id) else { throw MacroLibraryError.notFound(id) }
        m.steps = Self.moving(m.steps, fromOffsets: source, toOffset: destination)
        try update(m)
    }

    public func insertStep(_ step: MacroStep, in id: UUID, at index: Int? = nil) throws {
        guard var m = macro(id: id) else { throw MacroLibraryError.notFound(id) }
        m.steps.insert(step, at: min(max(index ?? m.steps.count, 0), m.steps.count))
        try update(m)
    }

    public func updateStep(_ step: MacroStep, in id: UUID) throws {
        guard var m = macro(id: id), let i = m.steps.firstIndex(where: { $0.id == step.id }) else { throw MacroLibraryError.notFound(id) }
        m.steps[i] = step
        try update(m)
    }

    public func removeSteps(in id: UUID, atOffsets offsets: IndexSet) throws {
        guard var m = macro(id: id) else { throw MacroLibraryError.notFound(id) }
        m.steps = m.steps.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        try update(m)
    }

    // MARK: Import / export

    /// Imports a Sonique `.json` macro or an Audacity `.txt` macro; returns the added macro.
    @discardableResult public func importMacro(from url: URL) throws -> Macro {
        let ext = url.pathExtension.lowercased()
        guard ext == Macro.fileExtension || ext == "txt" else { throw MacroLibraryError.unsupportedFile(url.pathExtension) }
        let data = try Data(contentsOf: url)
        switch ext {
        case Macro.fileExtension:
            var m = try Macro.decode(data)
            if m.isBuiltIn { m.id = UUID() }
            m.name = uniqueName(m.name)
            m.shortcut = nil
            return try add(m)
        case "txt":
            let name = uniqueName(url.deletingPathExtension().lastPathComponent)
            return try add(AudacityMacroImporter.importMacro(String(decoding: data, as: UTF8.self), name: name))
        default:
            throw MacroLibraryError.unsupportedFile(url.pathExtension)
        }
    }

    /// Writes a macro as a portable `.json` file.
    public func exportMacro(id: UUID, to url: URL) throws {
        guard let m = macro(id: id) else { throw MacroLibraryError.notFound(id) }
        try m.jsonData().write(to: url, options: .atomic)
    }

    // MARK: Private

    /// `List.onMove` semantics: `destination` is an index in the original array.
    static func moving<T>(_ items: [T], fromOffsets source: IndexSet, toOffset destination: Int) -> [T] {
        let moved = source.filter { items.indices.contains($0) }.map { items[$0] }
        var rest = items.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertAt = min(max(destination - source.count(in: 0..<min(destination, items.count)), 0), rest.count)
        rest.insert(contentsOf: moved, at: insertAt)
        return rest
    }

    private func fileURL(for id: UUID) -> URL {
        directory.appending(path: id.uuidString + "." + Macro.fileExtension, directoryHint: .notDirectory)
    }

    private func write(_ macro: Macro) throws {
        try macro.jsonData().write(to: fileURL(for: macro.id), options: .atomic)
        try reload()
    }

    private func checkShortcut(_ shortcut: String?, excluding id: UUID) throws {
        guard let shortcut, let other = macro(forShortcut: shortcut), other.id != id else { return }
        throw MacroLibraryError.shortcutInUse(shortcut: shortcut, macro: other.name)
    }

    /// `base`, or `base 2`, `base 3`… — the first name no macro uses.
    public func uniqueName(_ base: String) -> String {
        let names = Set(macros.map(\.name))
        guard names.contains(base) else { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }
}
