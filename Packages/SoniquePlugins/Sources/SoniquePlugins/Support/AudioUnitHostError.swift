import AudioToolbox
import Foundation

/// Failures surfaced by Audio Unit hosting, with user-presentable descriptions.
public enum AudioUnitHostError: Error, Sendable, Equatable, LocalizedError {
    /// No component with this type/subtype/manufacturer is registered on the system.
    case componentNotFound(AudioUnitComponentID)
    /// The component is not sandbox-safe; a sandboxed host cannot open it without the
    /// `com.apple.security.temporary-exception.audio-unit-host` entitlement (which Sonique does not carry).
    case notSandboxSafe(AudioUnitComponentID)
    /// Instantiation failed with an `OSStatus`.
    case instantiationFailed(AudioUnitComponentID, status: Int32)
    /// Instantiation did not complete in time (a hung plug-in or extension).
    case instantiationTimedOut(AudioUnitComponentID)
    /// The unit rejected every channel layout Sonique offered.
    case unsupportedFormat(AudioUnitComponentID, channels: Int, sampleRate: Double)
    /// `allocateRenderResources` failed.
    case renderResourcesFailed(AudioUnitComponentID, status: Int32)
    /// The out-of-process unit crashed or its connection was invalidated.
    case invalidated(AudioUnitComponentID)
    /// A preset or state blob could not be decoded or does not belong to this unit.
    case invalidPreset(String)
    /// Synchronous instantiation was requested on the main thread for a unit that must load asynchronously.
    case requiresAsynchronousInstantiation(AudioUnitComponentID)

    public var errorDescription: String? {
        switch self {
        case let .componentNotFound(id):
            String(localized: "The Audio Unit \(id.rawValue) is not installed.")
        case let .notSandboxSafe(id):
            String(localized: "The Audio Unit \(id.rawValue) is not sandbox-safe and cannot be opened by Sonique.")
        case let .instantiationFailed(id, status):
            String(localized: "The Audio Unit \(id.rawValue) could not be opened (error \(status)).")
        case let .instantiationTimedOut(id):
            String(localized: "The Audio Unit \(id.rawValue) took too long to open.")
        case let .unsupportedFormat(id, channels, rate):
            String(localized: "The Audio Unit \(id.rawValue) does not support \(channels) channel(s) at \(Int(rate)) Hz.")
        case let .renderResourcesFailed(id, status):
            String(localized: "The Audio Unit \(id.rawValue) could not prepare to render (error \(status)).")
        case let .invalidated(id):
            String(localized: "The Audio Unit \(id.rawValue) stopped responding and was disconnected.")
        case let .invalidPreset(reason):
            String(localized: "The preset could not be loaded: \(reason)")
        case let .requiresAsynchronousInstantiation(id):
            String(localized: "The Audio Unit \(id.rawValue) must be loaded in the background.")
        }
    }

    /// Maps an instantiation `NSError` to a typed error.
    static func instantiation(_ error: any Error, id: AudioUnitComponentID) -> AudioUnitHostError {
        let status = Int32(truncatingIfNeeded: (error as NSError).code)
        switch status {
        case Int32(userCanceledErr): return .notSandboxSafe(id)
        case kAudioComponentErr_InstanceInvalidated: return .invalidated(id)
        default: return .instantiationFailed(id, status: status)
        }
    }
}
