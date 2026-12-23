import Foundation
import JavaScriptCore
import os
import Synchronization

/// The JavaScriptCore side of `ScriptRuntime`.
///
/// Threading model: all JavaScript runs on one private serial dispatch queue that owns a dedicated
/// `JSVirtualMachine`; every `JSContext`/`JSValue` is created and used only there (hence
/// `@unchecked Sendable`: the mutable state below is queue-confined). Script API calls that need
/// the project hop to the main actor with `callMain`, which enqueues a main-actor task and blocks
/// the *script* thread (never the main thread) until it finishes. The main actor therefore stays
/// responsive while scripts run, and host calls are serialized with UI edits.
final class ScriptEngine: @unchecked Sendable {
    enum Mode { case fresh, console }

    struct Evaluation: Sendable {
        var value: CommandValue
        /// Console rendering of the value (JavaScript-side formatter; "undefined" preserved).
        var display: String
    }

    let control = ExecutionControl()
    private let queue = DispatchQueue(label: "com.macloving.sonique.script", qos: .userInitiated)
    private let logger = Logger(subsystem: "com.macloving.sonique", category: "Script")

    // Queue-confined state.
    private var virtualMachine: JSVirtualMachine?
    private var consoleContext: JSContext?
    private var bridge: HostBridge?
    private var sink: ConsoleSink?
    private var pendingException: JSValue?

    private let preludeSource: String?
    private let apiVersion: String

    init(apiVersion: String) {
        self.apiVersion = apiVersion
        preludeSource = Bundle.module.url(forResource: "prelude", withExtension: "js", subdirectory: "Runtime")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// Evaluates `source` on the script queue. `control.begin` must have been called.
    func evaluate(_ source: String, sourceURL: String, mode: Mode, bridge: HostBridge, sink: ConsoleSink,
                  options: ScriptRuntime.Options) async -> Result<Evaluation, ScriptError> {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.evaluateOnQueue(source, sourceURL: sourceURL, mode: mode, bridge: bridge, sink: sink, options: options))
            }
        }
    }

    /// Drops the console context (its globals are forgotten).
    func resetConsole() {
        queue.async { self.consoleContext = nil }
    }

    // MARK: Queue-confined implementation

    private func evaluateOnQueue(_ source: String, sourceURL: String, mode: Mode, bridge: HostBridge, sink: ConsoleSink,
                                 options: ScriptRuntime.Options) -> Result<Evaluation, ScriptError> {
        self.bridge = bridge
        self.sink = sink
        pendingException = nil
        defer {
            self.bridge = nil
            self.sink = nil
            pendingException = nil
        }
        let context: JSContext
        do {
            switch mode {
            case .fresh:
                context = try makeContext(options: options)
            case .console:
                if let existing = consoleContext {
                    context = existing
                } else {
                    context = try makeContext(options: options)
                    consoleContext = context
                }
            }
        } catch {
            return .failure(error)
        }
        ScriptWatchdog.arm(context, control: control, interval: options.watchdogInterval)
        let result = context.evaluateScript(source, withSourceURL: URL(string: sourceURL))
        ScriptWatchdog.disarm(context)

        if control.didTimeOut || control.isCancelled {
            if mode == .console { consoleContext = nil }
            return .failure(control.didTimeOut ? .timedOut : .cancelled)
        }
        if let exception = pendingException {
            return .failure(JSConversion.scriptError(exception, sourceURL: sourceURL))
        }
        let display = context.objectForKeyedSubscript("__soniqueFormatResult")?
            .call(withArguments: [result ?? JSValue(undefinedIn: context) as Any])?.toString() ?? "undefined"
        pendingException = nil
        return .success(Evaluation(value: JSConversion.commandValue(result), display: display))
    }

    private func makeContext(options: ScriptRuntime.Options) throws(ScriptError) -> JSContext {
        guard let preludeSource else { throw ScriptError(kind: .internalError, message: "The Sonique Script runtime is missing from the app bundle.") }
        let vm = virtualMachine ?? JSVirtualMachine()
        virtualMachine = vm
        guard let context = JSContext(virtualMachine: vm) else { throw ScriptError(kind: .internalError, message: "Could not create a JavaScript context.") }
        context.name = "Sonique Script"
        context.isInspectable = options.isInspectable
        context.exceptionHandler = { [unowned self] _, exception in self.pendingException = exception }
        installNatives(in: context, appVersion: options.appVersion)
        context.evaluateScript(preludeSource, withSourceURL: URL(string: "sonique-runtime.js"))
        if let exception = pendingException {
            pendingException = nil
            throw ScriptError(kind: .internalError, message: "Runtime failed to load: " + (exception.toString() ?? "unknown error"))
        }
        return context
    }

    private func installNatives(in context: JSContext, appVersion: String) {
        guard let native = JSValue(newObjectIn: context) else { return }
        let call: @convention(block) (String, JSValue) -> JSValue? = { [unowned self] op, args in self.nativeCall(op, args) }
        let read: @convention(block) (String, Double, Double, Double) -> JSValue? = { [unowned self] t, c, s, f in self.readSamples(t, c, s, f) }
        let write: @convention(block) (String, Double, Double, JSValue) -> Void = { [unowned self] t, c, s, d in self.writeSamples(t, c, s, d) }
        let sleep: @convention(block) (Double) -> Void = { [unowned self] ms in self.sleep(ms) }
        let log: @convention(block) (String, String) -> Void = { [unowned self] level, text in
            self.sink?.emit(ConsoleEntry.Kind(rawValue: level) ?? .log, text)
        }
        native.setObject(call, forKeyedSubscript: "call" as NSString)
        native.setObject(read, forKeyedSubscript: "readSamples" as NSString)
        native.setObject(write, forKeyedSubscript: "writeSamples" as NSString)
        native.setObject(sleep, forKeyedSubscript: "sleep" as NSString)
        native.setObject(log, forKeyedSubscript: "log" as NSString)
        native.setObject(apiVersion, forKeyedSubscript: "version" as NSString)
        native.setObject(appVersion, forKeyedSubscript: "appVersion" as NSString)
        var ids = [String: CommandValue]()
        for entry in CoreCommandCatalog.allEntries { ids[entry.key] = .string(entry.info.id) }
        native.setObject(JSConversion.jsValue(.object(ids), in: context), forKeyedSubscript: "coreIDs" as NSString)
        context.setObject(native, forKeyedSubscript: "__sonique_native" as NSString)
    }

    // MARK: Natives (script thread)

    private func throwJS(_ message: String) -> JSValue? {
        guard let context = JSContext.current() else { return nil }
        context.exception = JSValue(newErrorFromMessage: message, in: context)
        return JSValue(undefinedIn: context)
    }

    private func message(for error: any Error) -> String {
        if control.isCancelled { return "Script stopped." }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func nativeCall(_ op: String, _ args: JSValue) -> JSValue? {
        guard let context = JSContext.current() else { return nil }
        let a = JSConversion.commandValue(args)
        do {
            let result: CommandValue
            switch op {
            case "run":
                let id = a["id"]?.stringValue ?? ""
                let params = a["params"]?.objectValue ?? [:]
                result = try callMain { try await $0.run(id, params) }
            case "commands":
                result = try callMain { $0.commandsValue() }
            case "project":
                result = try callMain { $0.project() }
            case "open":
                let path = a["path"]?.stringValue ?? ""
                try callMain { try await $0.open(path: path) }
                result = .null
            case "export":
                let path = a["path"]?.stringValue ?? ""
                let format = a["format"]?.stringValue
                let options = a["options"]?.objectValue ?? [:]
                result = try callMain { try await $0.export(path: path, format: format, options: options) }
            default:
                return throwJS("Unknown runtime operation \(op).")
            }
            return JSConversion.jsValue(result, in: context)
        } catch {
            return throwJS(message(for: error))
        }
    }

    private func readSamples(_ track: String, _ channel: Double, _ start: Double, _ frames: Double) -> JSValue? {
        guard let context = JSContext.current() else { return nil }
        guard frames.isFinite, frames >= 0, frames <= Double(1 << 28), channel.isFinite, channel >= 0, start.isFinite else {
            return throwJS("samples.read: frames must be 0…268435456, channel ≥ 0 and start finite.")
        }
        do {
            let ch = Int(channel), n = Int(frames)
            let samples = try callMain { try $0.read(track: track, channel: ch, start: start, frames: n) }
            return JSConversion.makeFloat32Array(samples, in: context) ?? throwJS("Out of memory creating a Float32Array.")
        } catch {
            return throwJS(message(for: error))
        }
    }

    private func writeSamples(_ track: String, _ channel: Double, _ start: Double, _ data: JSValue) {
        guard let context = JSContext.current() else { return }
        guard channel.isFinite, channel >= 0, start.isFinite else {
            _ = throwJS("samples.write: channel must be ≥ 0 and start finite.")
            return
        }
        var samples = JSConversion.float32Array(data)
        if samples == nil, let converted = context.objectForKeyedSubscript("Float32Array")?.invokeMethod("from", withArguments: [data]) {
            samples = JSConversion.float32Array(converted)
        }
        guard let samples else {
            _ = throwJS("samples.write: expected a Float32Array or an array of numbers.")
            return
        }
        do {
            let ch = Int(channel)
            try callMain { try $0.write(track: track, channel: ch, start: start, samples: samples) }
        } catch {
            _ = throwJS(message(for: error))
        }
    }

    private func sleep(_ milliseconds: Double) {
        guard milliseconds.isFinite, milliseconds > 0 else { return }
        let end = ContinuousClock.now + .milliseconds(milliseconds)
        while ContinuousClock.now < end {
            if control.shouldTerminate() {
                _ = throwJS("Script stopped.")
                return
            }
            Thread.sleep(forTimeInterval: min(0.01, max(0, (end - ContinuousClock.now).seconds)))
        }
    }

    // MARK: Main-actor hop

    private final class ResultBox<T: Sendable>: Sendable {
        let value = Mutex<Result<T, any Error>?>(nil)
    }

    /// Runs `operation` on the main actor and blocks the script thread until it completes.
    private func callMain<T: Sendable>(_ operation: @escaping @MainActor @Sendable (HostBridge) async throws -> T) throws -> T {
        if control.shouldTerminate() { throw ScriptHostError.cancelled }
        guard let bridge else { throw ScriptError(kind: .internalError, message: "No host is attached.") }
        let box = ResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        let task = Task { @MainActor in
            let result: Result<T, any Error>
            do { result = .success(try await operation(bridge)) } catch { result = .failure(error) }
            box.value.withLock { $0 = result }
            done.signal()
        }
        control.setHostCallCancellation { task.cancel() }
        if control.isCancelled { task.cancel() }
        done.wait()
        control.setHostCallCancellation(nil)
        guard let result = box.value.withLock({ $0 }) else { throw ScriptError(kind: .internalError, message: "Host call did not complete.") }
        return try result.get()
    }
}

extension Duration {
    /// The duration in seconds as a `Double`.
    var seconds: Double {
        let c = components
        return Double(c.seconds) + Double(c.attoseconds) * 1e-18
    }
}
