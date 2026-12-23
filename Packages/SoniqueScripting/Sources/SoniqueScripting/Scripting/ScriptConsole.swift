import Foundation
import Observation
import Synchronization

/// One line of the scripting console transcript.
public struct ConsoleEntry: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        /// A line the user typed (echoed with a prompt).
        case input
        /// The value of an evaluated line.
        case result
        case log, info, warn, error
        /// Messages from Sonique itself (script started / finished / stopped).
        case system
    }

    public let id: Int
    public let kind: Kind
    public let text: String
    public let date: Date
}

/// The observable REPL model behind the Scripting Console: transcript, input draft and history.
@MainActor @Observable public final class ScriptConsole {
    public private(set) var entries: [ConsoleEntry] = []
    /// Previously submitted lines, oldest first.
    public private(set) var history: [String] = []
    /// The text in the input field.
    public var draft = ""
    /// Oldest entries are dropped beyond this count.
    public var maxEntries = 5_000
    public var maxHistory = 500

    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private var historyCursor: Int?

    public init() {}

    public func append(_ kind: ConsoleEntry.Kind, _ text: String) {
        entries.append(ConsoleEntry(id: nextID, kind: kind, text: text, date: Date()))
        nextID += 1
        if entries.count > maxEntries { entries.removeFirst(entries.count - maxEntries) }
    }

    public func clear() { entries.removeAll() }

    /// Records a submitted line in the history (consecutive duplicates collapse).
    public func recordHistory(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        historyCursor = nil
        guard !trimmed.isEmpty, history.last != line else { return }
        history.append(line)
        if history.count > maxHistory { history.removeFirst(history.count - maxHistory) }
    }

    /// ↑ in the input field: loads the previous history line into `draft`.
    @discardableResult public func previousHistory() -> String? {
        guard !history.isEmpty else { return nil }
        let i = max((historyCursor ?? history.count) - 1, 0)
        historyCursor = i
        draft = history[i]
        return draft
    }

    /// ↓ in the input field: loads the next history line (or clears past the newest).
    @discardableResult public func nextHistory() -> String? {
        guard let cursor = historyCursor else { return nil }
        if cursor + 1 < history.count {
            historyCursor = cursor + 1
            draft = history[cursor + 1]
            return draft
        }
        historyCursor = nil
        draft = ""
        return nil
    }

    /// Evaluates `draft` in `runtime`'s persistent console context and clears the input.
    public func submit(using runtime: ScriptRuntime) async {
        let line = draft
        guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        draft = ""
        await runtime.evaluate(line)
    }

    /// The transcript as plain text (Copy All / Save Transcript).
    public var transcript: String {
        entries.map { e in
            switch e.kind {
            case .input: "> " + e.text
            case .result: "← " + e.text
            case .warn: "⚠︎ " + e.text
            case .error: "✖︎ " + e.text
            default: e.text
            }
        }.joined(separator: "\n")
    }
}

/// Collects console output produced on the script thread and delivers it to a `ScriptConsole`
/// on the main actor in order. `flush()` is called before a run returns, so every line a script
/// logged is in the transcript by the time its caller resumes.
final class ConsoleSink: Sendable {
    private struct Pending {
        var items: [(ConsoleEntry.Kind, String)] = []
        var scheduled = false
        var dropped = 0
    }

    let console: ScriptConsole
    private let pending = Mutex(Pending())
    private static let maxPending = 10_000

    init(console: ScriptConsole) { self.console = console }

    /// Called on the script thread.
    func emit(_ kind: ConsoleEntry.Kind, _ text: String) {
        let needsSchedule = pending.withLock { p -> Bool in
            if p.items.count < ConsoleSink.maxPending { p.items.append((kind, text)) } else { p.dropped += 1 }
            guard !p.scheduled else { return false }
            p.scheduled = true
            return true
        }
        if needsSchedule { Task { @MainActor in self.flush() } }
    }

    @MainActor func flush() {
        let (items, dropped) = pending.withLock { p in
            defer { p = Pending() }
            return (p.items, p.dropped)
        }
        for (kind, text) in items { console.append(kind, text) }
        if dropped > 0 { console.append(.system, "… \(dropped) console messages dropped (output too fast).") }
    }
}
