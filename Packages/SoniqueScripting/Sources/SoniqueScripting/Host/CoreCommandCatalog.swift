import Foundation

/// The documented contract of every core command: names, categories, help and parameters.
///
/// `commands` are the non-effect commands the app implements in its `ScriptHost`; it can register
/// them verbatim. `canonicalEffects` document the effect commands (and parameter ids) built-in
/// macros and example scripts rely on; at runtime the real descriptions come from `EffectRegistry`
/// through `EffectCommands`.
public enum CoreCommandCatalog {
    /// A catalog entry: `key` is the `CoreCommandID` member name (also `sonique.core.<key>` in scripts).
    public struct Entry: Sendable, Hashable {
        public let key: String
        public let info: CommandInfo
    }

    /// Non-effect commands the app implements.
    public static let commands: [CommandInfo] = entries.map(\.info)

    /// Canonical effect commands (documentation and fallback metadata).
    public static let canonicalEffects: [CommandInfo] = effectEntries.map(\.info)

    /// Every entry keyed by its `CoreCommandID` member name (commands, then canonical effects).
    public static let allEntries: [Entry] = entries + effectEntries

    /// Looks up the documented description of a core or canonical effect command.
    public static func info(for id: String) -> CommandInfo? { byID[id] }

    private static let byID: [String: CommandInfo] = {
        var d = [String: CommandInfo]()
        for e in allEntries { d[e.info.id] = e.info }
        return d
    }()

    // MARK: Builders

    static func param(
        _ id: String, _ name: String, _ type: CommandParameterType, _ help: String,
        default value: CommandValue? = nil, choices: [String]? = nil, unit: String? = nil,
        min: Double? = nil, max: Double? = nil, optional: Bool = true
    ) -> CommandParameterInfo {
        CommandParameterInfo(id: id, name: name, type: type, defaultValue: value, choices: choices, help: help, minimum: min, maximum: max, unit: unit, isOptional: optional)
    }

    private static func entry(_ key: String, _ id: String, _ name: String, _ category: String, _ help: String, _ params: [CommandParameterInfo] = []) -> Entry {
        Entry(key: key, info: CommandInfo(id: id, name: name, category: category, help: help, parameters: params))
    }

    private static let tracksParam = param("tracks", "Tracks", .array, "Track ids to act on (default: keep the current track selection).")
    private static let trackParam = param("track", "Track", .track, "Track id.", optional: false)
    private static let promptParam = param("prompt", "Prompt", .string, "Message shown in the panel.")

    // MARK: Core commands

    private static let entries: [Entry] = [
        entry("selectAll", CoreCommandID.selectAll, "Select All", "Selection", "Selects all audio on all tracks."),
        entry("selectNone", CoreCommandID.selectNone, "Select None", "Selection", "Clears the selection."),
        entry("selectRange", CoreCommandID.selectRange, "Select Range", "Selection", "Selects a time range, optionally restricted to tracks.", [
            param("start", "Start", .time, "Start time in seconds (relative to `relativeTo`).", default: 0, unit: "s", optional: false),
            param("end", "End", .time, "End time in seconds (relative to `relativeTo`).", default: 0, unit: "s", optional: false),
            param("relativeTo", "Relative To", .choice, "Origin both times are offsets from.", default: "projectStart", choices: ["projectStart", "projectEnd", "selectionStart", "selectionEnd"]),
            tracksParam,
        ]),
        entry("selectTracks", CoreCommandID.selectTracks, "Select Tracks", "Selection", "Changes which tracks are selected.", [
            tracksParam,
            param("trackIndex", "First Track", .number, "Zero-based index of the first track (alternative to `tracks`).", min: 0),
            param("trackCount", "Track Count", .number, "Number of tracks from `trackIndex`.", default: 1, min: 1),
            param("mode", "Mode", .choice, "Replace, extend or reduce the track selection.", default: "set", choices: ["set", "add", "remove"]),
        ]),
        entry("selectClip", CoreCommandID.selectClip, "Select Clip", "Selection", "Selects a clip's time range on its track.", [
            trackParam, param("clip", "Clip", .string, "Clip id.", optional: false),
        ]),
        entry("setCursor", CoreCommandID.setCursor, "Set Cursor", "Selection", "Places the edit cursor (empty selection).", [
            param("time", "Time", .time, "Cursor position in seconds.", default: 0, unit: "s", optional: false),
        ]),
        entry("undo", CoreCommandID.undo, "Undo", "Edit", "Undoes the last change."),
        entry("redo", CoreCommandID.redo, "Redo", "Edit", "Redoes the last undone change."),
        entry("cut", CoreCommandID.cut, "Cut", "Edit", "Cuts the selection to the clipboard (ripples later audio)."),
        entry("copy", CoreCommandID.copy, "Copy", "Edit", "Copies the selection to the clipboard."),
        entry("paste", CoreCommandID.paste, "Paste", "Edit", "Pastes the clipboard at the cursor."),
        entry("delete", CoreCommandID.delete, "Delete", "Edit", "Deletes the selection (ripples later audio)."),
        entry("duplicate", CoreCommandID.duplicate, "Duplicate", "Edit", "Copies the selection into a new track."),
        entry("splitCut", CoreCommandID.splitCut, "Split Cut", "Edit", "Cuts the selection leaving a gap."),
        entry("splitDelete", CoreCommandID.splitDelete, "Split Delete", "Edit", "Deletes the selection leaving a gap."),
        entry("silenceAudio", CoreCommandID.silenceAudio, "Silence Audio", "Edit", "Replaces the selection with silence."),
        entry("trimAudio", CoreCommandID.trimAudio, "Trim Audio", "Edit", "Removes everything outside the selection on the selected tracks."),
        entry("split", CoreCommandID.split, "Split", "Edit", "Splits clips at the selection boundaries."),
        entry("splitNew", CoreCommandID.splitNew, "Split New", "Edit", "Moves the selection into a new track."),
        entry("join", CoreCommandID.join, "Join", "Edit", "Joins the clips in the selection."),
        entry("detachAtSilences", CoreCommandID.detachAtSilences, "Detach at Silences", "Edit", "Splits clips wherever the selection contains silence."),
        entry("addLabel", CoreCommandID.addLabel, "Add Label", "Labels", "Adds a label; returns the new label id.", [
            param("start", "Start", .time, "Start time (default: selection start).", unit: "s"),
            param("end", "End", .time, "End time (default: `start`, a point label).", unit: "s"),
            param("text", "Text", .string, "Label text.", default: ""),
            param("track", "Label Track", .track, "Label track id (default: the first label track, created if needed)."),
        ]),
        entry("removeLabel", CoreCommandID.removeLabel, "Remove Label", "Labels", "Removes a label.", [
            param("label", "Label", .string, "Label id.", optional: false),
        ]),
        entry("editLabel", CoreCommandID.editLabel, "Edit Label", "Labels", "Changes a label's text or times.", [
            param("label", "Label", .string, "Label id.", optional: false),
            param("text", "Text", .string, "New text."),
            param("start", "Start", .time, "New start time.", unit: "s"),
            param("end", "End", .time, "New end time.", unit: "s"),
        ]),
        entry("addTrack", CoreCommandID.addTrack, "Add Track", "Tracks", "Adds a track; returns the new track id.", [
            param("kind", "Kind", .choice, "Track kind.", default: "audio", choices: ["audio", "label"]),
            param("name", "Name", .string, "Track name (default: automatic)."),
            param("channels", "Channels", .number, "1 = mono, 2 = stereo (audio tracks).", default: 1, min: 1, max: 2),
        ]),
        entry("removeTrack", CoreCommandID.removeTrack, "Remove Track", "Tracks", "Removes a track.", [trackParam]),
        entry("setTrack", CoreCommandID.setTrack, "Set Track", "Tracks", "Changes track properties; omitted ones are unchanged.", [
            trackParam,
            param("name", "Name", .string, "New name."),
            param("gain", "Gain", .number, "Gain in dB.", unit: "dB", min: -36, max: 36),
            param("pan", "Pan", .number, "Pan, −1 (left) … 1 (right).", min: -1, max: 1),
            param("mute", "Mute", .bool, "Mute state."),
            param("solo", "Solo", .bool, "Solo state."),
        ]),
        entry("mixAndRender", CoreCommandID.mixAndRender, "Mix and Render", "Tracks", "Mixes the selected tracks into one new track.", [tracksParam]),
        entry("stereoToMono", CoreCommandID.stereoToMono, "Stereo to Mono", "Tracks", "Mixes the selected stereo tracks down to mono.", [tracksParam]),
        entry("setProjectRate", CoreCommandID.setProjectRate, "Set Project Rate", "Project", "Changes the project sample rate.", [
            param("rate", "Rate", .number, "Sample rate in Hz.", default: 48_000, unit: "Hz", min: 8_000, max: 384_000, optional: false),
        ]),
        entry("setTempo", CoreCommandID.setTempo, "Set Tempo", "Project", "Changes the project tempo.", [
            param("bpm", "Tempo", .number, "Beats per minute.", default: 120, unit: "BPM", min: 20, max: 400, optional: false),
        ]),
        entry("newProject", CoreCommandID.newProject, "New Project", "File", "Creates a new empty project and makes it current."),
        entry("openProject", CoreCommandID.openProject, "Open", "File", "Opens a project or audio file as the current project.", [
            param("path", "Path", .string, "Absolute path.", optional: false),
        ]),
        entry("importAudio", CoreCommandID.importAudio, "Import Audio", "File", "Imports an audio file into new tracks.", [
            param("path", "Path", .string, "Absolute path.", optional: false),
            param("start", "Start", .time, "Timeline position (default 0).", unit: "s"),
        ]),
        entry("save", CoreCommandID.save, "Save", "File", "Saves the current project."),
        entry("exportAudio", CoreCommandID.exportAudio, "Export Audio", "File", "Exports the project; see the export option keys for the remaining parameters.", [
            param("path", "Path", .string, "Destination file (default: ask with a save panel)."),
            param("format", "Format", .string, "File extension: wav, aiff, caf, flac, alac, m4a, mp3, opus, ogg.", default: "wav"),
        ] + ExportOptionKey.all.map { param($0.key, $0.key, .string, $0.help) }),
        entry("exportMultiple", CoreCommandID.exportMultiple, "Export Multiple", "File", "Exports one file per label region or per track.", [
            param("folder", "Folder", .string, "Destination folder (default: ask).", optional: true),
            param("format", "Format", .string, "File extension.", default: "wav"),
            param("splitBy", "Split By", .choice, "What defines each file.", default: "labels", choices: ["labels", "tracks"]),
            param("nameTemplate", "File Names", .string, "Template with {label}, {track}, {n}, {project}.", default: "{n} {label}"),
        ]),
        entry("exportLabels", CoreCommandID.exportLabels, "Export Labels", "File", "Writes labels as an Audacity-compatible .txt file.", [
            param("path", "Path", .string, "Destination file.", optional: false),
        ]),
        entry("chooseFolder", CoreCommandID.chooseFolder, "Choose Folder", "File", "Asks the user for a folder and grants access; returns its path or null.", [promptParam]),
        entry("chooseFile", CoreCommandID.chooseFile, "Choose File", "File", "Asks the user for a file and grants access; returns its path or null.", [
            promptParam, param("types", "Types", .array, "Allowed file extensions (default: audio files)."),
        ]),
        entry("play", CoreCommandID.play, "Play", "Transport", "Starts playback of the selection (or from the cursor)."),
        entry("stop", CoreCommandID.stop, "Stop", "Transport", "Stops playback or recording."),
        entry("seek", CoreCommandID.seek, "Seek", "Transport", "Moves the playhead.", [
            param("time", "Time", .time, "Position in seconds.", default: 0, unit: "s", optional: false),
        ]),
        entry("measureLoudness", CoreCommandID.measureLoudness, "Measure Loudness", "Analysis",
              "EBU R128 measurement of the selection (or whole tracks). Returns { integrated, momentaryMax, shortTermMax, range, truePeak, peak, rms }.", [tracksParam]),
    ]
}
