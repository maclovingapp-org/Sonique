import Darwin
import Foundation
import JavaScriptCore
import Synchronization

/// Cancellation and time-limit state shared between the main actor (Stop button) and the script
/// thread (watchdog callback, `sleep`, host calls).
final class ExecutionControl: Sendable {
    private struct State {
        var cancelled = false
        var timedOut = false
        var deadline: ContinuousClock.Instant?
        var cancelHostCall: (@Sendable () -> Void)?
        var interval = 0.05
    }

    private let state = Mutex(State())

    /// Resets for a new run. Called on the main actor *before* the job is queued, so a Stop that
    /// arrives before the script thread picks the job up is not lost.
    func begin(timeLimit: Duration?) {
        state.withLock { s in
            s = State()
            s.deadline = timeLimit.map { ContinuousClock.now + $0 }
        }
    }

    /// Requests termination; also cancels the host call the script is blocked in, if any.
    func requestCancel() {
        let cancelHost = state.withLock { s -> (@Sendable () -> Void)? in
            s.cancelled = true
            return s.cancelHostCall
        }
        cancelHost?()
    }

    var isCancelled: Bool { state.withLock { $0.cancelled } }
    var didTimeOut: Bool { state.withLock { $0.timedOut } }

    /// True when the script must stop (cancelled, or past its deadline). Called by the watchdog.
    func shouldTerminate() -> Bool {
        state.withLock { s in
            if s.cancelled { return true }
            if let d = s.deadline, ContinuousClock.now >= d {
                s.timedOut = true
                return true
            }
            return false
        }
    }

    /// Watchdog period in seconds of script execution.
    var watchdogInterval: Double {
        get { state.withLock { $0.interval } }
        set { state.withLock { $0.interval = max(newValue, 0.001) } }
    }

    /// Registers how to cancel the host call currently in flight (`nil` when it completes).
    func setHostCallCancellation(_ cancel: (@Sendable () -> Void)?) {
        state.withLock { $0.cancelHostCall = cancel }
    }
}

/// Pre-emptive termination of runaway scripts through JavaScriptCore's watchdog.
///
/// `JSContextGroupSetExecutionTimeLimit` is exported by JavaScriptCore but declared only in its
/// private headers, so it is resolved with `dlsym`. The watchdog calls back every `interval`
/// seconds of JavaScript execution; the callback returns true (terminate) once `ExecutionControl`
/// says so. JavaScriptCore does not re-arm the watchdog after a callback returns false, so the
/// callback re-arms it itself (supported: the watchdog lock is not held during the callback).
/// Termination is uncatchable by script code, and the context stays usable afterwards.
/// If the symbol is ever unavailable, stopping falls back to the cooperative checks in host calls
/// and `sleep` (a tight `while (true) {}` could then not be interrupted).
enum ScriptWatchdog {
    typealias ShouldTerminate = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
    typealias SetLimit = @convention(c) (JSContextGroupRef?, Double, ShouldTerminate?, UnsafeMutableRawPointer?) -> Void
    typealias ClearLimit = @convention(c) (JSContextGroupRef?) -> Void

    private static let setLimit: SetLimit? = symbol("JSContextGroupSetExecutionTimeLimit").map { unsafeBitCast($0, to: SetLimit.self) }
    private static let clearLimit: ClearLimit? = symbol("JSContextGroupClearExecutionTimeLimit").map { unsafeBitCast($0, to: ClearLimit.self) }

    /// `dlsym(RTLD_DEFAULT, name)` (RTLD_DEFAULT is `(void *)-2` on Darwin).
    private static func symbol(_ name: String) -> UnsafeMutableRawPointer? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
    }

    /// Whether pre-emptive termination is available.
    static var isAvailable: Bool { setLimit != nil && clearLimit != nil }

    /// Arms the watchdog for every context in `context`'s group. `control` must outlive the run.
    @discardableResult static func arm(_ context: JSContext, control: ExecutionControl, interval: Double) -> Bool {
        guard let setLimit, let ref = context.jsGlobalContextRef else { return false }
        control.watchdogInterval = interval
        setLimit(JSContextGetGroup(ref), control.watchdogInterval, { ctx, info in ScriptWatchdog.check(ctx, info) }, Unmanaged.passUnretained(control).toOpaque())
        return true
    }

    /// Watchdog callback: terminate, or re-arm for another period.
    private static func check(_ ctx: JSContextRef?, _ info: UnsafeMutableRawPointer?) -> Bool {
        guard let info else { return true }
        let control = Unmanaged<ExecutionControl>.fromOpaque(info).takeUnretainedValue()
        if control.shouldTerminate() { return true }
        if let ctx, let setLimit {
            setLimit(JSContextGetGroup(ctx), control.watchdogInterval, { ctx, info in ScriptWatchdog.check(ctx, info) }, info)
        }
        return false
    }

    static func disarm(_ context: JSContext) {
        guard let clearLimit, let ref = context.jsGlobalContextRef else { return }
        clearLimit(JSContextGetGroup(ref))
    }
}
