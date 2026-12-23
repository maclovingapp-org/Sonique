import Foundation

/// The application side of macros and Sonique Script.
///
/// The app implements this once, on the main actor, on top of its real command set (menus, effects,
/// export…). Macros (`MacroRunner`) and scripts (`ScriptRuntime`) drive the project exclusively
/// through it, so everything a user can do from a menu is scriptable.
///
/// - Every effect in `EffectRegistry` is exposed as a command `effect.<descriptor id>` whose
///   parameters are the effect's `ParamSpec`s (see `EffectCommands`).
/// - The non-effect commands the app must implement are listed in `CoreCommandCatalog`
///   (ids in `CoreCommandID`).
/// - Saved macros may be exposed as `macro.<uuid>` commands (see `MacroLibrary.commandInfos`).
///
/// Every mutating call must register an undo step, exactly as the equivalent menu command would.
@MainActor public protocol ScriptHost: AnyObject {
    /// Every command the host can execute right now.
    var commands: [CommandInfo] { get }

    /// Executes a command. Parameter keys have already been matched to the command's declared
    /// parameter ids by `ParameterResolver`. Throws `ScriptHostError` (or any error) on failure.
    func execute(_ commandID: String, _ parameters: [String: CommandValue]) async throws -> CommandValue

    /// A snapshot of the project. Shape (all times in seconds):
    /// `{ name, rate, tempo, duration, selection: {start, end, tracks: [id]},
    ///    tracks: [{ id, name, kind: "audio"|"label"|"time", channels, gain, pan, mute, solo,
    ///               clips: [{id, name, start, end}], labels: [{id, start, end, text}] }] }`
    func projectInfo() -> CommandValue

    /// Reads `frames` samples of one channel of an audio track starting at `start` seconds.
    /// Regions without clips read as silence. The result always has exactly `frames` elements.
    func readSamples(track: String, channel: Int, start: Double, frames: Int) throws -> [Float]

    /// Replaces the audio of one channel starting at `start` seconds with `samples` (undoable).
    func writeSamples(track: String, channel: Int, start: Double, samples: [Float]) throws

    /// Opens (imports) an audio file or project as the current project.
    func openFile(_ url: URL) async throws

    /// Exports the current project. `format` is a file extension ("wav", "mp3", "flac"…);
    /// `options` follow the keys documented in `ExportOptionKey`.
    func exportFile(_ url: URL, format: String, options: [String: CommandValue]) async throws

    /// Writes a line to the application log (os.Logger) — used for macro and script run summaries.
    func log(_ message: String)
}

/// Errors a host (or the scripting layer on its behalf) reports for a command.
public enum ScriptHostError: Error, Sendable, Hashable, LocalizedError {
    case unknownCommand(String)
    case invalidParameter(command: String, parameter: String, reason: String)
    case missingParameter(command: String, parameter: String)
    case unknownTrack(String)
    case invalidRange(String)
    case commandFailed(command: String, reason: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case let .unknownCommand(id): "Unknown command “\(id)”."
        case let .invalidParameter(c, p, r): "\(c): invalid value for “\(p)”: \(r)"
        case let .missingParameter(c, p): "\(c): missing required parameter “\(p)”."
        case let .unknownTrack(id): "No track with id “\(id)”."
        case let .invalidRange(r): "Invalid range: \(r)"
        case let .commandFailed(c, r): "\(c) failed: \(r)"
        case .cancelled: "Cancelled."
        }
    }
}

/// Keys understood in the `options` of `ScriptHost.exportFile` and the `file.export` command.
public enum ExportOptionKey {
    /// "project" (default), "selection" or "tracks".
    public static let range = "range"
    /// Track ids to export when `range` is "tracks".
    public static let tracks = "tracks"
    /// Output sample rate in Hz (default: project rate).
    public static let sampleRate = "sampleRate"
    /// Output channel count (1 or 2; default: automatic).
    public static let channels = "channels"
    /// PCM bit depth for WAV/AIFF/CAF/FLAC (16, 24, 32; 32 means float for WAV/CAF).
    public static let bitDepth = "bitDepth"
    /// Lossy bit rate in kbps (MP3, AAC, Opus).
    public static let bitRate = "bitRate"
    /// Lossy quality 0–10 (Vorbis, VBR MP3/AAC).
    public static let quality = "quality"
    /// Bit-rate mode for MP3/AAC: "cbr", "abr" or "vbr".
    public static let bitRateMode = "bitRateMode"
    /// Apply master effects (default true).
    public static let includeMasterEffects = "includeMasterEffects"
    /// Normalize on export (bool).
    public static let normalize = "normalize"
    /// Metadata object: title, artist, album, trackNumber, year, genre, comments…
    public static let metadata = "metadata"
    /// Overwrite an existing file (default false: the host picks a unique name).
    public static let overwrite = "overwrite"

    /// Every key, for documentation.
    public static let all: [(key: String, help: String)] = [
        (range, "\"project\" (default), \"selection\" or \"tracks\"."),
        (tracks, "Track ids to export when range is \"tracks\"."),
        (sampleRate, "Output sample rate in Hz (default: project rate)."),
        (channels, "Output channel count, 1 or 2 (default: automatic)."),
        (bitDepth, "PCM bit depth: 16, 24 or 32 (32 = float for WAV/CAF)."),
        (bitRate, "Lossy bit rate in kbps (MP3, AAC, Opus)."),
        (quality, "Lossy quality 0–10 (Vorbis, VBR MP3/AAC)."),
        (bitRateMode, "\"cbr\", \"abr\" or \"vbr\" (MP3/AAC)."),
        (includeMasterEffects, "Render master effects (default true)."),
        (normalize, "Normalize on export (default false)."),
        (metadata, "Object with title, artist, album, trackNumber, year, genre, comments…"),
        (overwrite, "Replace an existing file (default false: a unique name is chosen)."),
    ]
}
