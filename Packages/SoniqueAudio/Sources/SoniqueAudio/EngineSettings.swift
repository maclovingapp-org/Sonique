import Foundation

/// User-facing engine configuration (Audio Setup, Recording and Playback preferences).
/// The app persists it; assigning `AudioEngine.settings` applies changes immediately.
public struct EngineSettings: Codable, Sendable, Hashable {
    /// Output device UID; nil follows the system default output.
    public var outputDeviceUID: String?
    /// Input device UID; nil follows the system default input.
    public var inputDeviceUID: String?
    /// Nominal device sample rate to set when the engine opens the device; nil leaves it.
    public var deviceSampleRate: Double?
    /// I/O buffer size in frames (32…4096).
    public var bufferFrames: Int
    /// Take exclusive ("hog") access to the output device while the engine uses it.
    public var exclusiveMode: Bool
    /// Per-device user latency offset in milliseconds (added to compensation), keyed by device UID.
    public var latencyOffsetsMs: [String: Double]
    /// Measured round-trip latency in milliseconds, keyed by "outputUID|inputUID".
    public var measuredRoundTripMs: [String: Double]
    public var soloMode: SoloMode
    /// Hear other tracks while recording.
    public var overdub: Bool
    /// Hear the input through the output (software playthrough).
    public var softwarePlaythrough: Bool
    /// Seconds between committing recorded blocks to disk (crash loses at most this much).
    public var recordingFlushInterval: Double
    public var metronomeEnabled: Bool
    public var metronomeGainDB: Double
    /// Cut preview: seconds played before and after the selection.
    public var cutPreviewBefore: Double
    public var cutPreviewAfter: Double
    /// "Play before/after selection start/end" lengths.
    public var playBeforeLength: Double
    public var playAfterLength: Double
    /// Keyboard scrub speed (× normal) and fast multiplier (⇧).
    public var keyboardScrubSpeed: Double
    public var keyboardScrubFastSpeed: Double
    /// Short seek step for keyboard stepping (seconds).
    public var seekStep: Double

    public init() {
        outputDeviceUID = nil
        inputDeviceUID = nil
        deviceSampleRate = nil
        bufferFrames = 512
        exclusiveMode = false
        latencyOffsetsMs = [:]
        measuredRoundTripMs = [:]
        soloMode = .additive
        overdub = true
        softwarePlaythrough = false
        recordingFlushInterval = 5
        metronomeEnabled = false
        metronomeGainDB = -6
        cutPreviewBefore = 2
        cutPreviewAfter = 1
        playBeforeLength = 1
        playAfterLength = 1
        keyboardScrubSpeed = 1
        keyboardScrubFastSpeed = 2
        seekStep = 1
    }

    static func roundTripKey(output: String?, input: String?) -> String { "\(output ?? "default")|\(input ?? "default")" }
}

/// Non-modal notices for the UI (shown as banners, never alerts).
public enum EngineNotice: Sendable, Hashable {
    /// The output device went away; playback moved to `fallback`.
    case outputDeviceLost(name: String, fallback: String?)
    /// The input device went away; recording/monitoring continues on `fallback`.
    case inputDeviceLost(name: String, fallback: String?, whileRecording: Bool)
    /// Input was lost for a moment while recording (see the "Recording dropouts" labels).
    case recordingDropout(at: Double)
    /// Recorded audio can't be written (the disk is full or gone); audio from here on may be lost.
    case recordingWriteFailed(String)
    case deviceError(String)
}

/// Events the engine emits (transport changes, countdown ticks, notices).
public enum EngineEvent: Sendable, Hashable {
    case transportChanged(AudioEngine.TransportState)
    /// Playback reached the end of the project or play range.
    case reachedEnd
    /// Recording count-in: beats remaining before recording starts (3, 2, 1).
    case countdown(Int)
    case recordingStarted
    case recordingStopped
    case previewFinished
    case devicesChanged
    case notice(EngineNotice)
}
