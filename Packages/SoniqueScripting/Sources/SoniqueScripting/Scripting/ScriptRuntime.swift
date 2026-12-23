import Foundation
import JavaScriptCore
import Observation
import os

/// Sonique Script: JavaScriptCore scripting with a `sonique` API over the app's commands.
///
/// **Threading.** Scripts execute on a private serial queue with their own `JSVirtualMachine`
/// (see `ScriptEngine`); the main actor is never blocked. Each call a script makes into the
/// project (`sonique.run`, `samples.read`…) hops to the main actor, runs there, and returns.
/// `run` and `evaluate` are `async` and resume on the main actor once the script finishes.
///
/// **Stop contract.** `stop()` returns immediately and moves `state` to `.stopping`. A script in
/// JavaScript code is terminated by the JavaScriptCore watchdog within `watchdogInterval`; a script
/// blocked in a host call gets that call's task cancelled and is terminated as soon as the call
/// returns; `sleep` wakes early. `run` then throws `ScriptError` of kind `.cancelled` and `state`
/// returns to `.idle`. The Stop button should be enabled while `isRunning`.
///
/// **Contexts.** `run` uses a fresh global context each time (top-level `let`/`const` do not leak
/// between runs). `evaluate` (the console) uses one persistent context until `resetConsole()`.
@MainActor @Observable public final class ScriptRuntime {
    /// Version of the scripting API (`sonique.version`).
    public nonisolated static let apiVersion = "1.0"

    /// Runtime settings (Settings ▸ Scripting).
    public struct Options: Sendable, Hashable {
        /// Scripts running longer than this are terminated (`nil` = no limit).
        public var timeLimit: Duration?
        /// Exposed as `sonique.appVersion`.
        public var appVersion: String
        /// Allow Safari's Web Inspector to attach to script contexts (Develop menu).
        public var isInspectable: Bool
        /// How often the watchdog checks for Stop / the time limit, in seconds of script execution.
        public var watchdogInterval: Double

        public init(timeLimit: Duration? = nil, appVersion: String = "", isInspectable: Bool = false, watchdogInterval: Double = 0.05) {
            self.timeLimit = timeLimit
            self.appVersion = appVersion
            self.isInspectable = isInspectable
            self.watchdogInterval = watchdogInterval
        }
    }

    public enum State: Sendable, Hashable {
        case idle
        case running(name: String)
        case stopping
    }

    /// The console transcript and REPL input model.
    public let console: ScriptConsole
    public var options: Options
    public private(set) var state: State = .idle
    /// The error of the most recent run or evaluation, if it failed.
    public private(set) var lastError: ScriptError?
    /// How long the most recent run took.
    public private(set) var lastDuration: Duration?

    public var isRunning: Bool { state != .idle }

    @ObservationIgnored private let host: any ScriptHost
    @ObservationIgnored private let engine = ScriptEngine(apiVersion: ScriptRuntime.apiVersion)
    @ObservationIgnored private let sink: ConsoleSink
    @ObservationIgnored private let logger = Logger(subsystem: "com.macloving.sonique", category: "Script")
    @ObservationIgnored private let signposter = OSSignposter(subsystem: "com.macloving.sonique", category: "Script")

    public init(host: any ScriptHost, console: ScriptConsole = ScriptConsole(), options: Options = Options()) {
        self.host = host
        self.console = console
        self.options = options
        sink = ConsoleSink(console: console)
    }

    /// Whether Stop can interrupt tight JavaScript loops (JavaScriptCore watchdog available).
    public nonisolated static var supportsPreemptiveStop: Bool { ScriptWatchdog.isAvailable }

    /// Runs a complete script in a fresh context and returns the value of its last statement.
    /// Throws `ScriptError`.
    @discardableResult public func run(_ source: String, name: String = "Untitled") async throws -> CommandValue {
        let sourceURL = Self.sourceURL(for: name)
        if let syntax = Self.checkSyntax(source, name: name) {
            lastError = syntax
            console.append(.error, syntax.localizedDescription)
            throw syntax
        }
        console.append(.system, "Running “\(name)”…")
        let outcome = try await execute(source, sourceURL: sourceURL, mode: .fresh, name: name)
        switch outcome {
        case let .success(evaluation):
            let seconds = lastDuration.map { String(format: "%.2f s", $0.seconds) } ?? ""
            console.append(.system, "“\(name)” finished in \(seconds).")
            host.log("Script “\(name)” finished in \(seconds).")
            return evaluation.value
        case let .failure(error):
            console.append(error.kind == .cancelled || error.kind == .timeLimitExceeded ? .system : .error, error.localizedDescription)
            host.log("Script “\(name)” failed: \(error.localizedDescription)")
            throw error
        }
    }

    /// Runs a script document.
    @discardableResult public func run(_ document: ScriptDocument) async throws -> CommandValue {
        try await run(document.source, name: document.name)
    }

    /// Evaluates one console line in the persistent console context, echoing the input and the
    /// result (or error) to the transcript and recording it in the history.
    @discardableResult public func evaluate(_ line: String) async -> Result<CommandValue, ScriptError> {
        console.recordHistory(line)
        console.append(.input, line)
        let outcome: Result<ScriptEngine.Evaluation, ScriptError>
        do {
            outcome = try await execute(line, sourceURL: Self.sourceURL(for: "console"), mode: .console, name: "console")
        } catch {
            console.append(.error, error.localizedDescription)
            return .failure(error)
        }
        switch outcome {
        case let .success(evaluation):
            console.append(.result, evaluation.display)
            return .success(evaluation.value)
        case let .failure(error):
            console.append(error.kind == .exception || error.kind == .syntax ? .error : .system, error.localizedDescription)
            return .failure(error)
        }
    }

    /// Requests the running script to stop (see the Stop contract above).
    public func stop() {
        guard case .running = state else { return }
        state = .stopping
        engine.control.requestCancel()
    }

    /// Forgets every global defined in the console.
    public func resetConsole() {
        engine.resetConsole()
        console.append(.system, "Console context reset.")
    }

    /// Checks JavaScript syntax without running anything (`JSCheckScriptSyntax`). Returns nil when
    /// the source parses.
    public nonisolated static func checkSyntax(_ source: String, name: String = "Untitled") -> ScriptError? {
        guard let ctx = JSGlobalContextCreate(nil) else { return nil }
        defer { JSGlobalContextRelease(ctx) }
        let script = JSStringCreateWithCFString(source as CFString)
        let url = JSStringCreateWithCFString(sourceURL(for: name) as CFString)
        defer {
            JSStringRelease(script)
            JSStringRelease(url)
        }
        var exception: JSValueRef?
        guard !JSCheckScriptSyntax(ctx, script, url, 1, &exception) else { return nil }
        guard let exception, let context = JSContext(jsGlobalContextRef: ctx), let value = JSValue(jsValueRef: exception, in: context) else {
            return ScriptError(kind: .syntax, message: "SyntaxError")
        }
        return JSConversion.scriptError(value, sourceURL: sourceURL(for: name), kind: .syntax)
    }

    /// The `sourceURL` stack traces use for a script name.
    nonisolated static func sourceURL(for name: String) -> String {
        let safe = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: ":"))) ?? "script"
        return "sonique-script:" + safe
    }

    // MARK: Private

    private func execute(_ source: String, sourceURL: String, mode: ScriptEngine.Mode, name: String) async throws(ScriptError) -> Result<ScriptEngine.Evaluation, ScriptError> {
        guard state == .idle else { throw ScriptError.busy }
        state = .running(name: name)
        lastError = nil
        engine.control.begin(timeLimit: options.timeLimit)
        let bridge = HostBridge(host: host)
        let interval = signposter.beginInterval("Script", "\(name, privacy: .public)")
        let clock = ContinuousClock()
        let started = clock.now
        let outcome = await engine.evaluate(source, sourceURL: sourceURL, mode: mode, bridge: bridge, sink: sink, options: options)
        lastDuration = clock.now - started
        signposter.endInterval("Script", interval)
        sink.flush()
        state = .idle
        if case let .failure(error) = outcome {
            lastError = error
            logger.info("Script \(name, privacy: .public) ended: \(error.localizedDescription, privacy: .public)")
        }
        return outcome
    }
}
