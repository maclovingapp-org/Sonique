import Foundation

/// Stable identifiers of the core commands macros and scripts rely on.
///
/// The app implements every non-effect id listed in `CoreCommandCatalog.commands`. Effect ids
/// (`effect.*`) are produced from `EffectRegistry` as `effect.<descriptor id>`; the canonical effect
/// ids below are the ones built-in macros, the Audacity importer and the example scripts use, so the
/// registry must provide descriptors with these ids (or the app must register aliases for them).
public enum CoreCommandID {
    /// Prefix of every effect, generator and analyzer command.
    public static let effectPrefix = "effect."
    /// Prefix of saved-macro commands (`macro.<uuid>`).
    public static let macroPrefix = "macro."

    // MARK: Selection
    public static let selectAll = "select.all"
    public static let selectNone = "select.none"
    /// start, end (seconds), relativeTo ("projectStart" | "projectEnd" | "selectionStart" | "selectionEnd"), tracks ([id]).
    public static let selectRange = "select.range"
    /// tracks ([id]) or trackIndex/trackCount, mode ("set" | "add" | "remove").
    public static let selectTracks = "select.tracks"
    /// track, clip — selects a clip's time range on its track.
    public static let selectClip = "select.clip"
    /// time — places the edit cursor (empty selection).
    public static let setCursor = "select.cursor"

    // MARK: Edit
    public static let undo = "edit.undo"
    public static let redo = "edit.redo"
    public static let cut = "edit.cut"
    public static let copy = "edit.copy"
    public static let paste = "edit.paste"
    public static let delete = "edit.delete"
    public static let duplicate = "edit.duplicate"
    public static let splitCut = "edit.splitCut"
    public static let splitDelete = "edit.splitDelete"
    public static let silenceAudio = "edit.silenceAudio"
    public static let trimAudio = "edit.trimAudio"
    public static let split = "edit.split"
    public static let splitNew = "edit.splitNew"
    public static let join = "edit.join"
    public static let detachAtSilences = "edit.detachAtSilences"

    // MARK: Labels
    /// start, end, text, track (optional label track id) → new label id.
    public static let addLabel = "label.add"
    public static let removeLabel = "label.remove"
    public static let editLabel = "label.edit"

    // MARK: Tracks
    /// kind ("audio" | "label"), name, channels → new track id.
    public static let addTrack = "track.add"
    public static let removeTrack = "track.remove"
    /// track, plus any of name, gain (dB), pan (−1…1), mute, solo.
    public static let setTrack = "track.set"
    public static let mixAndRender = "track.mixAndRender"
    public static let stereoToMono = "track.stereoToMono"

    // MARK: Project
    public static let setProjectRate = "project.setRate"
    public static let setTempo = "project.setTempo"

    // MARK: Files
    public static let newProject = "file.new"
    public static let openProject = "file.open"
    public static let importAudio = "file.import"
    public static let save = "file.save"
    /// path (optional: asks when missing), format, plus `ExportOptionKey` options.
    public static let exportAudio = "file.export"
    public static let exportMultiple = "file.exportMultiple"
    public static let exportLabels = "file.exportLabels"
    /// prompt → absolute path of a folder the user picked (sandbox access granted), or null.
    public static let chooseFolder = "file.chooseFolder"
    /// prompt, types → absolute path of a file the user picked, or null.
    public static let chooseFile = "file.chooseFile"

    // MARK: Transport
    public static let play = "transport.play"
    public static let stop = "transport.stop"
    public static let seek = "transport.seek"

    // MARK: Analysis
    /// tracks (optional) → { integrated, momentaryMax, shortTermMax, range, truePeak } (LUFS / dBTP).
    public static let measureLoudness = "analyze.loudness"

    // MARK: Canonical effects (provided by EffectRegistry)
    public static let amplify = "effect.amplify"
    public static let normalize = "effect.normalize"
    public static let loudnessNormalization = "effect.loudnessNormalization"
    public static let compressor = "effect.compressor"
    public static let limiter = "effect.limiter"
    public static let fadeIn = "effect.fadeIn"
    public static let fadeOut = "effect.fadeOut"
    public static let highPass = "effect.highPass"
    public static let lowPass = "effect.lowPass"
    public static let notch = "effect.notch"
    public static let bassTreble = "effect.bassTreble"
    public static let graphicEQ = "effect.graphicEQ"
    public static let filterCurveEQ = "effect.filterCurveEQ"
    public static let noiseReduction = "effect.noiseReduction"
    public static let noiseSuppression = "effect.noiseSuppression"
    public static let noiseGate = "effect.noiseGate"
    public static let clickRemoval = "effect.clickRemoval"
    public static let clipFix = "effect.clipFix"
    public static let repair = "effect.repair"
    public static let truncateSilence = "effect.truncateSilence"
    public static let echo = "effect.echo"
    public static let reverb = "effect.reverb"
    public static let changePitch = "effect.changePitch"
    public static let changeTempo = "effect.changeTempo"
    public static let changeSpeed = "effect.changeSpeed"
    public static let paulstretch = "effect.paulstretch"
    public static let phaser = "effect.phaser"
    public static let wahwah = "effect.wahwah"
    public static let tremolo = "effect.tremolo"
    public static let distortion = "effect.distortion"
    public static let reverse = "effect.reverse"
    public static let invert = "effect.invert"
    public static let repeatAudio = "effect.repeat"
    public static let tone = "effect.tone"
    public static let noise = "effect.noise"
    public static let chirp = "effect.chirp"
    public static let dtmf = "effect.dtmf"
    public static let silence = "effect.silence"

    /// `effect.<id>` for a registry descriptor id (idempotent).
    public static func effect(_ descriptorID: String) -> String {
        descriptorID.hasPrefix(effectPrefix) ? descriptorID : effectPrefix + descriptorID
    }

    /// `macro.<uuid>` for a saved macro.
    public static func macro(_ id: UUID) -> String { macroPrefix + id.uuidString }
}
