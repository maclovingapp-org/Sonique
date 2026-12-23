import AudioToolbox
import Foundation
import Synchronization

/// Where an Audio Unit's code runs.
public enum AudioUnitLoadingPolicy: String, Sendable, Codable, CaseIterable {
    /// Out of process (default): a crashing plug-in only takes down its hosting service, and third-party
    /// code never has to pass Sonique's Hardened Runtime library validation.
    case outOfProcess
    /// Out of process, retrying in-process only if the out-of-process load fails.
    case outOfProcessWithInProcessFallback
    /// In process (lowest render overhead, no crash isolation). Only sandbox-safe units load.
    case inProcess

    var primaryOptions: AudioComponentInstantiationOptions {
        self == .inProcess ? .loadInProcess : .loadOutOfProcess
    }
}

/// Instantiates `AUAudioUnit`s and wraps them in `AudioUnitHost`s.
enum AudioUnitLoader {
    /// Default wait before an instantiation is reported as hung.
    static let defaultTimeout: Duration = .seconds(10)

    /// Asynchronous instantiation (never blocks the caller's thread).
    static func load(_ id: AudioUnitComponentID, policy: AudioUnitLoadingPolicy, timeout: Duration) async throws(AudioUnitHostError) -> AudioUnitHost {
        do {
            return try await attempt(id, options: policy.primaryOptions, timeout: timeout)
        } catch {
            guard policy == .outOfProcessWithInProcessFallback, error != .notSandboxSafe(id), error != .componentNotFound(id) else { throw error }
            PluginsLog.hosting.notice("Out-of-process load of \(id.rawValue, privacy: .public) failed (\(error.localizedDescription, privacy: .public)); retrying in process")
            return try await attempt(id, options: .loadInProcess, timeout: timeout)
        }
    }

    /// Blocking instantiation for synchronous call sites. Must not be called on the main thread
    /// for units that require asynchronous instantiation (the completion may need the main thread).
    static func loadBlocking(_ id: AudioUnitComponentID, policy: AudioUnitLoadingPolicy, timeout: Duration) throws(AudioUnitHostError) -> AudioUnitHost {
        guard let flags = registeredFlags(id) else { throw .componentNotFound(id) }
        if Thread.isMainThread && flags.contains(.requiresAsyncInstantiation) {
            throw .requiresAsynchronousInstantiation(id)
        }
        let box = ResultBox()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            let result: Result<AudioUnitHost, AudioUnitHostError>
            do throws(AudioUnitHostError) { result = .success(try await load(id, policy: policy, timeout: timeout)) } catch { result = .failure(error) }
            box.store(result)
            semaphore.signal()
        }
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        guard semaphore.wait(timeout: .now() + seconds + 1) == .success, let result = box.take() else {
            throw .instantiationTimedOut(id)
        }
        return try result.get()
    }

    /// True when Sonique runs in the App Sandbox (the shipping app; tests may not be).
    static let isSandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil

    /// The registered component's flags (sandbox-safe, v3, async-only…); nil when not installed.
    static func registeredFlags(_ id: AudioUnitComponentID) -> AudioComponentFlags? {
        var description = id.componentDescription
        guard let component = AudioComponentFindNext(nil, &description) else { return nil }
        var registered = AudioComponentDescription()
        guard AudioComponentGetDescription(component, &registered) == noErr else { return nil }
        return AudioComponentFlags(rawValue: registered.componentFlags)
    }

    private static func attempt(_ id: AudioUnitComponentID, options: AudioComponentInstantiationOptions, timeout: Duration) async throws(AudioUnitHostError) -> AudioUnitHost {
        guard let flags = registeredFlags(id) else { throw .componentNotFound(id) }
        // In the sandbox, instantiating a v2 unit that isn't sandbox-safe makes macOS show a "lower the
        // security settings" alert for every attempt. Refuse before asking.
        if isSandboxed && !flags.contains(.sandboxSafe) && !flags.contains(.isV3AudioUnit) { throw .notSandboxSafe(id) }
        let signpost = PluginsLog.signposter.beginInterval("AU instantiate", "\(id.rawValue, privacy: .public)")
        defer { PluginsLog.signposter.endInterval("AU instantiate", signpost) }
        let once = ResumeOnce()
        let result: Result<AudioUnitHost, AudioUnitHostError> = await withCheckedContinuation { continuation in
            once.install(continuation)
            AUAudioUnit.instantiate(with: id.componentDescription, options: options) { unit, error in
                if let error {
                    // A sandboxed host receives a unit *and* userCanceledErr for non-sandbox-safe v2 units.
                    once.resume(.failure(AudioUnitHostError.instantiation(error, id: id)))
                } else if let unit {
                    once.resume(.success(AudioUnitHost(unit: unit, id: id)))
                } else {
                    once.resume(.failure(.instantiationFailed(id, status: -1)))
                }
            }
            once.setTimeout(Task.detached {
                do {
                    try await Task.sleep(for: timeout)
                    once.resume(.failure(.instantiationTimedOut(id)))
                } catch {
                    // Cancelled: the unit loaded (or failed) first.
                }
            })
        }
        switch result {
        case let .success(host):
            PluginsLog.hosting.info("Loaded \(id.rawValue, privacy: .public) \(host.isOutOfProcess ? "out of process" : "in process", privacy: .public)")
            return host
        case let .failure(error):
            PluginsLog.hosting.error("Could not load \(id.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }
}

/// Resumes a continuation exactly once (completion vs. timeout race) and cancels the timeout.
private final class ResumeOnce: Sendable {
    typealias Continuation = CheckedContinuation<Result<AudioUnitHost, AudioUnitHostError>, Never>
    private let state = Mutex<(continuation: Continuation?, timeout: Task<Void, Never>?)>((nil, nil))

    func install(_ continuation: Continuation) {
        state.withLock { $0.continuation = continuation }
    }

    func setTimeout(_ task: Task<Void, Never>) {
        let alreadyResumed = state.withLock { value -> Bool in
            guard value.continuation != nil else { return true }
            value.timeout = task
            return false
        }
        if alreadyResumed { task.cancel() }
    }

    func resume(_ result: Result<AudioUnitHost, AudioUnitHostError>) {
        let taken = state.withLock { value -> (Continuation?, Task<Void, Never>?) in
            let taken = (value.continuation, value.timeout)
            value = (nil, nil)
            return taken
        }
        taken.1?.cancel()
        taken.0?.resume(returning: result)
    }
}

/// Hands a result from a detached task to a blocked thread.
private final class ResultBox: Sendable {
    private let value = Mutex<Result<AudioUnitHost, AudioUnitHostError>?>(nil)
    func store(_ result: Result<AudioUnitHost, AudioUnitHostError>) { value.withLock { $0 = result } }
    func take() -> Result<AudioUnitHost, AudioUnitHostError>? { value.withLock { $0 } }
}
