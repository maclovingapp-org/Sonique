import Foundation
import SoniqueCore

/// How a command relates to the project, which decides when it is blocked (UX rebuild §1.7).
public enum CommandClass: String, Sendable {
    /// Changes the project. Unavailable while a sheet is open, a task runs or a recording is in progress.
    case edit
    /// Playback, recording, selection and navigation. Unavailable under a sheet or a task; while recording
    /// only Record, Stop and Play/Pause stay live.
    case transport
    /// Changes how the project is shown. Always available.
    case view
    /// App-level (windows, Help, Settings). Always available.
    case app
}

extension CommandClass {
    /// The class of a command from its ID, for commands that don't declare one.
    static func inferred(for id: CommandID) -> CommandClass {
        let r = id.rawValue
        let viewLike: Set<String> = ["edit.typeToCreateLabel", "tracks.syncLock", "tracks.rippleTrack", "tracks.alignMoveSelection", "tracks.effectsRack", "tools.macros", "tools.scriptConsole", "tools.commandPalette", "tools.screenshot", "file.revealInFinder", "transport.audioSetup", "transport.rescanDevices"]
        if viewLike.contains(r) { return .view }
        if r.hasPrefix("transport.") || r.hasPrefix("select.") || r.hasPrefix("nav.") {
            // Recording options are settings, not transport.
            let options: Set<String> = ["transport.overdub", "transport.playthrough", "transport.soundActivated", "transport.metronome", "transport.countdown", "transport.pinnedHead", "transport.speedUp", "transport.speedDown"]
            return options.contains(r) ? .view : .transport
        }
        let editPrefixes = ["edit.", "tracks.", "fx.", "gen.", "an.", "macro."]
        if editPrefixes.contains(where: r.hasPrefix) { return .edit }
        let editIDs: Set<String> = ["file.importAudio", "file.importLabels", "file.importRaw", "file.importSampleData", "file.importAudacity",
                                    "file.exportAudio", "file.exportSelection", "file.exportTracks", "file.exportMultiple", "file.exportLabels",
                                    "file.exportChapters", "file.exportAndShare", "file.metadata", "file.compact", "file.revert", "file.browseVersions",
                                    "tools.runScript", "tools.gainStaging"]
        if editIDs.contains(r) { return .edit }
        if r.hasPrefix("view.") { return .view }
        return .app
    }
}

/// Whether a command can run now and, when it can't, why in plain words.
public struct CommandAvailability: Equatable, Sendable {
    public var isEnabled: Bool
    public var reason: String?
    public static let available = CommandAvailability(isEnabled: true, reason: nil)
    public static func unavailable(_ reason: String?) -> CommandAvailability { CommandAvailability(isEnabled: false, reason: reason) }
}

extension DocumentModel {
    /// True while a sheet is open, a progress task runs, or a recording is in progress (C-03, S-01).
    public var blocksEditing: Bool { sheet != nil || hud != nil || isRecording }

    /// Plain words for why editing is blocked right now, or nil.
    public var editingBlockedReason: String? {
        if isRecording { return "Stop recording first" }
        if hud != nil { return "Wait for the current task to finish, or cancel it" }
        if sheet != nil { return "Close the open sheet first" }
        return nil
    }
}

extension SoniqueCommand {
    /// Commands that stay live while recording.
    static let liveWhileRecording: Set<CommandID> = ["transport.record", "transport.stop", "transport.playStop", "transport.recordNewTrack", "transport.stopGoBack"]

    /// The single availability rule every surface uses.
    @MainActor
    public func availability(_ ctx: CommandContext) -> CommandAvailability {
        if requiresDocument && ctx.document == nil { return .unavailable("Open a project first") }
        if let d = ctx.document {
            switch commandClass {
            case .edit:
                if let r = d.editingBlockedReason { return .unavailable(r) }
            case .transport:
                if d.hud != nil { return .unavailable("Wait for the current task to finish, or cancel it") }
                if d.sheet != nil { return .unavailable("Close the open sheet first") }
                if d.isRecording && !Self.liveWhileRecording.contains(id) { return .unavailable("Stop recording first") }
            case .view, .app:
                break
            }
        }
        guard isEnabled(ctx) else { return .unavailable(unavailableReason?(ctx) ?? Self.fallbackReason(id)) }
        return .available
    }

    /// Plain words for why a command can't run, for commands without a reason of their own (§1.11 question 4).
    static func fallbackReason(_ id: CommandID) -> String {
        let s = id.rawValue
        let exact: [String: String] = [
            "edit.undo": "There is nothing to undo", "edit.redo": "There is nothing to redo",
            "edit.copy": "Select audio, a clip or a marker first", "edit.cut": "Select audio, a clip or a marker first",
            "edit.duplicate": "Select audio or a clip first",
            "edit.paste": "Copy or cut something first", "edit.pasteNew": "Copy or cut something first",
            "edit.insertPreserveSync": "Copy or cut something first",
            "edit.nudgeLeft": "Select a clip or some audio to nudge", "edit.nudgeRight": "Select a clip or some audio to nudge",
            "edit.splitAtSilences": "Add some audio first", "edit.detachAtSilences": "Add some audio first",
            "file.browseVersions": "Save the project first", "file.revert": "Save the project first",
            "file.revealInFinder": "Save the project first", "file.compact": "There is no undo history to clear",
            "file.exportChapters": "Add markers first", "file.exportLabels": "Add markers first",
            "fx.repeatLast": "Use an effect first, then you can repeat it", "gen.repeatLast": "Generate something first, then you can repeat it",
            "an.repeatLast": "Analyze something first, then you can repeat it",
            "fx.getNoiseProfile": "Select a few seconds of noise first",
            "select.cursorToStored": "Store a selection first", "select.retrieveSelection": "Store a selection first",
            "select.spectralHigherPeak": "Make a spectral selection first", "select.spectralLowerPeak": "Make a spectral selection first",
            "tracks.colorChoose": "Add a second track first", "tracks.transcribe": "Add an audio track first",
            "tracks.syncLockGroup": "Select two or more tracks first", "tracks.syncLockUngroup": "Select a track that is in a group",
            "tracks.splitStereo": "Select a stereo track first", "tracks.splitStereoMono": "Select a stereo track first",
            "tracks.swapChannels": "Select a stereo track first", "tracks.mixStereoToMono": "Select a stereo track first",
            "tracks.makeStereo": "Select two mono tracks first",
            "transport.clearLoop": "There is no loop to clear", "transport.punchAndRoll": "Select an audio track and put the playhead in it",
        ]
        if let r = exact[s] { return r }
        if s.hasPrefix("edit.clip") || s.hasSuffix("Clips") { return "Select a clip first" }
        if s.hasPrefix("tracks.align.") { return "Select a track with audio first" }
        if s.hasPrefix("tracks.") { return "Select a track first" }
        return "Not available right now"
    }
}
