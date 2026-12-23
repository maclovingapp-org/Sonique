import Foundation

/// A failure while checking or running a Sonique Script.
public struct ScriptError: Error, Sendable, Hashable, LocalizedError {
    public enum Kind: String, Sendable, Hashable, Codable {
        /// The source does not parse.
        case syntax
        /// An uncaught JavaScript exception (including errors thrown by commands).
        case exception
        /// The user pressed Stop.
        case cancelled
        /// The script ran longer than `ScriptRuntime.Options.timeLimit`.
        case timeLimitExceeded
        /// Another script is already running in this runtime.
        case busy
        /// The runtime itself failed (resources missing, JavaScriptCore error).
        case internalError
    }

    public var kind: Kind
    /// The JavaScript error text, e.g. "TypeError: undefined is not an object".
    public var message: String
    /// 1-based line in the user's script, when known.
    public var line: Int?
    /// 1-based column in the user's script, when known.
    public var column: Int?
    /// The JavaScript stack trace, when available.
    public var stack: String?

    public init(kind: Kind, message: String, line: Int? = nil, column: Int? = nil, stack: String? = nil) {
        self.kind = kind
        self.message = message
        self.line = line
        self.column = column
        self.stack = stack
    }

    public var errorDescription: String? {
        switch kind {
        case .cancelled: return "Script stopped."
        case .timeLimitExceeded: return "Script stopped: it ran longer than the time limit."
        case .busy: return "Another script is running. Stop it first."
        default:
            guard let line else { return message }
            return "Line \(line): \(message)"
        }
    }

    static let cancelled = ScriptError(kind: .cancelled, message: "Script stopped.")
    static let timedOut = ScriptError(kind: .timeLimitExceeded, message: "Time limit exceeded.")
    static let busy = ScriptError(kind: .busy, message: "Another script is running.")

    /// Finds the first `url:line:column` frame of `sourceURL` in a JavaScriptCore stack trace.
    static func location(in stack: String, sourceURL: String) -> (line: Int, column: Int)? {
        for frame in stack.split(separator: "\n") {
            guard let range = frame.range(of: sourceURL + ":") else { continue }
            let parts = frame[range.upperBound...].split(separator: ":")
            if let l = parts.first.flatMap({ Int($0) }) {
                return (l, parts.dropFirst().first.flatMap { Int($0) } ?? 0)
            }
        }
        return nil
    }
}
