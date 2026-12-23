import AppKit
import Foundation
import Observation
import os
import SoniqueAudio
import SoniqueCore
import SoniqueDSP

/// Non-modal message shown at the bottom of the window.
public struct Toast: Identifiable, Equatable, Sendable {
    public enum Style: Sendable { case info, success, warning, error }
    public let id = UUID()
    public var message: String
    public var style: Style
    public var actionTitle: String?

    public init(_ message: String, style: Style = .info, actionTitle: String? = nil) {
        self.message = message
        self.style = style
        self.actionTitle = actionTitle
    }
}

/// What the current playback was started as, for what happens when it ends.
public enum PlaybackMode: Equatable, Sendable {
    case normal
    /// Play Selection: the playhead goes back to `start` when it ends.
    case selection(start: Double)
}

/// A question that needs a yes before a destructive action.
public struct UserConfirmation: Equatable, Sendable {
    public var title: String
    public var message: String
    /// The confirming button, one verb ("Clear History", "Remove", "Replace").
    public var action: String
    public var destructive: Bool

    public init(title: String, message: String, action: String, destructive: Bool = false) {
        self.title = title
        self.message = message
        self.action = action
        self.destructive = destructive
    }

    /// Asks with an alert (the app's default).
    @MainActor public static func askWithAlert(_ c: UserConfirmation) -> Bool {
        let alert = NSAlert()
        alert.messageText = c.title
        alert.informativeText = c.message
        let button = alert.addButton(withTitle: c.action)
        button.hasDestructiveAction = c.destructive
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// A cancellable long-running task shown as a glass capsule HUD.
@MainActor
@Observable
public final class ProgressHUDState: Identifiable {
    public let id = UUID()
    public var title: String
    public var fraction: Double?
    public var detail: String?
    @ObservationIgnored public var cancel: (() -> Void)?

    public init(title: String, fraction: Double? = nil, cancel: (() -> Void)? = nil) {
        self.title = title
        self.fraction = fraction
        self.cancel = cancel
    }
}

/// App-wide clipboard for audio/labels (cross-document aware).
@MainActor
public final class ClipboardService {
    public static let shared = ClipboardService()
    public private(set) var content: Clipboard?
    /// Store holding the clipboard's blocks.
    public private(set) var sourceStore: BlockStore?
    public private(set) var changeCount = 0

    public func set(_ c: Clipboard, from store: BlockStore) throws {
        // Own immutable copies (APFS clones where possible) independently of the source document.
        let owned = try BlockStore.temporary()
        do { try store.export(c.blockIDs, toPackage: owned.workingDirectory) }
        catch {
            try? FileManager.default.removeItem(at: owned.workingDirectory)
            throw error
        }
        let previous = sourceStore?.workingDirectory
        content = c
        sourceStore = owned
        if let previous { try? FileManager.default.removeItem(at: previous) }
        changeCount += 1
        // Put a plain-text marker on the system pasteboard so other apps' paste doesn't
        // resurrect stale text; audio paste from other apps is handled via file URLs.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(format: "Sonique audio (%.3f s)", c.duration), forType: .string)
        pasteboardChangeCount = NSPasteboard.general.changeCount
    }

    /// Pasteboard change count after our last write; if it moved, another app copied something.
    public private(set) var pasteboardChangeCount = -1

    public var isStale: Bool { NSPasteboard.general.changeCount != pasteboardChangeCount }
}

/// Everything one open project window needs: the undoable model, live view state,
/// panels, sheets and long-running tasks. Engine/IO integrations live in extensions.
@MainActor
@Observable
public final class DocumentModel {
    public private(set) var store: ProjectStore
    public let timeline = TimelineViewModel()
    public let settings: AppSettings
    public var panels = PanelLayout()
    /// Timer Record's waiting task and its start time (S-07).
    @ObservationIgnored var timerRecordTask: Task<Void, Never>?
    public var timerRecordStart: Date?
    /// Temporary folders holding files made for File ▸ Share… (removed when the window closes).
    @ObservationIgnored var shareFolders: [URL] = []
    /// What panels remember between tabs (P-43).
    public let panelState = PanelState()
    public var sheet: DocumentSheet?
    /// The playhead while stopped or paused (UX rebuild §1.3). Saved in the project's view state.
    public var playheadPosition: Double = 0
    /// True after Pause: the state word is PAUSED and Play continues from the playhead.
    public var isPausedAtPlayhead = false
    /// Where the current playback started (Stop and Go Back returns here).
    public var playbackStart: Double?
    public var playbackMode = PlaybackMode.normal
    /// Set by Cancel on an import's progress; the rest of the batch is skipped (S-03).
    public var importBatchCancelled = false
    /// The track a ⇧-click on a header extends from (T-24).
    public var trackAnchorID: TrackID?
    /// The selection edge Shift-arrows move (T-49).
    public var activeSelectionEdgeIsStart = false
    /// The Audio Setup popover under the title bar's input key (Playback ▸ Audio Setup…, ⌥⌘A).
    public var showAudioSetup = false {
        didSet { if !showAudioSetup { audioSetupOffersRecord = false } }
    }
    /// False for documents made by tests and snapshots: they never open the real microphone.
    @ObservationIgnored public private(set) var engineStarted = true
    /// Audio Setup opened by New Recording shows Start Recording (A-34).
    public var audioSetupOffersRecord = false
    /// A track whose name is being edited in its header (double-click or the … menu's Rename, T-25).
    public var renamingTrackID: TrackID?
    /// A track whose color popover is open (the dot or the … menu's Color…, T-30).
    public var colorPickerTrackID: TrackID?
    /// The title bar's name is being edited in place (C-23).
    public var isRenaming = false
    /// Renames the saved project file (set by the app's document).
    @ObservationIgnored public var onRename: ((String) -> Void)?
    /// The Effects picker (workflow bar key, deck key, context menu).
    public var showEffectPicker = false
    /// Observable so the guide appears and advances immediately.
    public var quickStartStep: Int?
    /// Where the controls the Quick Start points at are in the window, reported by the controls themselves.
    var coachFrames: [QuickStartCoach.Target: CGRect] = [:]
    /// Banners across the top of the timeline tray (§1.8).
    public var banners: [Banner] = []
    /// The deck's hint line (hover names and "done" messages).
    public let hints = ConsoleHintState()
    #if DEBUG
    /// Debug only: draws the recording look (LCD, transport keys, needle) without opening any input, for
    /// snapshots. Never records.
    public var debugForceRecordingLook = false
    #endif
    public var hud: ProgressHUDState?
    public var displayName: String = "Untitled"
    /// URL of the saved package (nil while untitled).
    public var fileURL: URL?
    /// Changed since the last save (the title bar says "Edited").
    public var isEdited = false
    @ObservationIgnored var editRevision: UInt64 = 0
    /// Last-applied effect (Repeat Last Effect ⌘R), generator and analyzer.
    public var lastEffect: (id: String, parameters: EffectParameters)?
    public var lastGenerator: (id: String, parameters: EffectParameters)?
    public var lastAnalyzer: (id: String, parameters: EffectParameters)?
    /// Captured noise profile (Noise Reduction step 1).
    public var noiseProfile: NoiseProfile?
    /// Label being edited in place (type-to-create / double-click).
    public var editingLabelID: LabelID?
    /// Rack the Add Effect flow targets (nil = derive from selection).
    /// The chain Track Effects shows when an FX key or the chain pop-up chose one. It holds while the
    /// selected tracks stay as they were, or while `rackPinned` is on (P-20). Read `currentRackTarget`.
    public var rackTarget: RackTarget? {
        didSet { rackTargetChosenFor = selectedTrackIDs }
    }
    /// The selected tracks when `rackTarget` was chosen.
    var rackTargetChosenFor: Set<TrackID> = []
    /// The pin in Track Effects' header: keep showing the chosen chain whatever is selected.
    public var rackPinned = false
    /// Rack effect whose sheet is open.
    public var editingRackEffect: (target: RackTarget, id: UUID)?
    /// The most recent import task (scripts and macros await it).
    @ObservationIgnored public var pendingImport: Task<Void, Never>?
    /// Finished analyzer runs by id (for the report sheet).
    public var analysisRuns: [UUID: AnalysisRun] = [:]
    /// The window's track canvas (for reveal/scroll requests).
    @ObservationIgnored weak var trackArea: TrackAreaView?
    /// Live level readouts (installed by the audio integration).
    @ObservationIgnored public weak var meterSource: (any MeterSource)?

    /// Asks the person to confirm a destructive action. Tests replace it; the app shows an alert.
    @ObservationIgnored public var confirm: @MainActor (UserConfirmation) -> Bool = UserConfirmation.askWithAlert
    @ObservationIgnored public var onEdited: (() -> Void)?
    @ObservationIgnored public var onModelChange: ((ProjectChange) -> Void)?
    @ObservationIgnored let log = Logger(subsystem: "com.macloving.sonique", category: "Document")
    @ObservationIgnored public var extensions: [String: AnyObject] = [:]

    /// This document's audio engine (idle-free when stopped).
    public let engine: AudioEngine
    /// What recording goes through: the engine in the app, a simulated input in tests.
    public var recorder: any DocumentRecorder
    /// What playback goes through: the engine in the app, a simulated transport in tests.
    public var transport: any DocumentTransport
    @ObservationIgnored let meterBridge: EngineMeterBridge
    @ObservationIgnored var engineTasks: [Task<Void, Never>] = []
    /// Recording journals to delete once the document has been saved.
    @ObservationIgnored var pendingJournals: [URL] = []
    @ObservationIgnored var keyboardScrubEnd: Task<Void, Never>?
    @ObservationIgnored var effectPreviewTask: Task<Void, Never>?

    public init(store: ProjectStore, settings: AppSettings = .shared, startEngine: Bool = true) {
        self.store = store
        self.settings = settings
        engine = AudioEngine(settings: settings.prefs.engineSettings(), effectFactory: SoniqueEffects.factory, observeHardware: startEngine)
        meterBridge = EngineMeterBridge(engine: engine)
        meterSource = meterBridge
        recorder = EngineRecorder(engine: engine)
        transport = EngineTransport(engine: engine)
        playheadPosition = max(store.project.viewState.cursor, 0)
        timeline.contentDuration = store.project.duration
        loadViewState()
        wireStore()
        engineStarted = startEngine
        if startEngine { startAudio() }
    }

    private func wireStore() {
        store.onChange = { [weak self] change in
            guard let self else { return }
            if change.contains(.document) {
                self.editRevision &+= 1
                if !self.isEdited { self.isEdited = true }
                self.onEdited?()
            }
            if change.contains(.audio) { self.projectAudioChanged() }
            self.onModelChange?(change)
        }
    }

    /// Swaps in a freshly loaded project (Revert to Saved, a restored version). Playback, the title's save
    /// state and the view all follow the new project (A-03).
    public func replaceProject(store newStore: ProjectStore) {
        editRevision &+= 1
        if recorder.isRecording { _ = recorder.stop() }
        transport.stop()
        stopPreview()
        store = newStore
        wireStore()
        isEdited = false
        playheadPosition = max(newStore.project.viewState.cursor, 0)
        isPausedAtPlayhead = false
        editingLabelID = nil
        rackTarget = nil
        editingRackEffect = nil
        analysisRuns = [:]
        loadViewState()
        projectAudioChanged()
        timeline.redrawToken &+= 1
        onModelChange?(.all)
    }

    /// Copies the project's saved view state (zoom, scroll, time format, snap) into the live view.
    func loadViewState() {
        let v = store.project.viewState
        if let saved = v.panels {
            let drawers = panels.drawerDocks
            panels = PanelLayout(saved: saved)
            panels.drawerDocks = drawers
        }
        timeline.timeFormat = v.timeFormat
        timeline.snap = v.snap
        if v.pointsPerSecond > 0 {
            timeline.pointsPerSecond = v.pointsPerSecond
            timeline.scrollTime = v.scrollTime
            timeline.headerWidth = min(max(v.headerWidth, TimelineViewModel.headerWidthRange.lowerBound), TimelineViewModel.headerWidthRange.upperBound)
        }
    }

    public var project: Project { store.project }
    public var selection: Selection {
        get { store.selection }
        set { store.selection = newValue }
    }

    public var behavior: EditBehavior { settings.prefs.behaviors.edit }
    public var timeContext: TimeContext { TimeContext(sampleRate: project.sampleRate, tempo: project.tempo, timeSignature: project.timeSignature) }

    /// Copies live view state into the model before saving.
    public func captureViewState() {
        store.updateViewState { v in
            v.pointsPerSecond = timeline.pointsPerSecond
            v.scrollTime = timeline.scrollTime
            v.timeFormat = timeline.timeFormat
            v.snap = timeline.snap
            v.headerWidth = timeline.headerWidth
            v.cursor = playheadPosition
            v.panels = panels.saved
        }
    }

    /// Gives the keyboard back to the lanes after a control was used (T-18).
    public func focusLanes() {
        guard let lanes = trackArea?.laneView, let w = lanes.window else { return }
        if !(w.firstResponder is NSText) { w.makeFirstResponder(lanes) }
    }

    // MARK: Rename (C-23)

    /// Click on the project name: an unsaved project is saved (and named) first; a saved one is renamed in place.
    public func beginRename() {
        if fileURL == nil { AppController.shared.run("file.saveAs", document: self) } else { isRenaming = true }
    }

    public func finishRename(_ name: String) {
        isRenaming = false
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != displayName else { return }
        onRename?(n)
    }

    // MARK: Messages

    /// Messages (§1.8): information and success go to the status line as a "done" message; a warning is the
    /// reason an action could not happen and goes to the status line too; an error is a banner that stays.
    public func toast(_ message: String, style: Toast.Style = .info) {
        switch style {
        case .info, .success: hints.show(message)
        case .warning: hints.block(message)
        case .error: banner(Banner(message, style: .error))
        }
    }

    /// An error as a banner in plain words, with the technical text behind Details (S-02, A-29).
    public func present(_ error: any Error, doing what: String? = nil) {
        let technical = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        log.error("\(technical, privacy: .public)")
        banner(Banner(Self.plainWords(for: error, doing: what), style: .error, details: technical))
    }

    /// One plain sentence for an error; the technical text goes behind Details.
    static func plainWords(for error: any Error, doing what: String?) -> String {
        if error is EditError || error is TaskBusyError || error is RecordingError {
            return (error as? LocalizedError)?.errorDescription ?? "That didn't work."
        }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && (ns.code == NSFileWriteOutOfSpaceError) { return "There isn't enough free disk space." }
        if ns.domain == NSCocoaErrorDomain && (ns.code == NSFileWriteNoPermissionError || ns.code == NSFileReadNoPermissionError) {
            return "Sonique isn't allowed to use that file or folder. Choose another place."
        }
        if let what { return "\(what) didn't work. Check that the file or folder is still there, then try again." }
        return "That didn't work. Details has the technical reason."
    }

    /// Runs an undoable edit. A reason it can't happen goes to the status line; any other error is a banner.
    /// Returns false on failure.
    @discardableResult
    public func edit(_ name: String, coalesce: Bool = false, _ body: (inout Project, inout Selection) throws -> Void) -> Bool {
        // With no time selection, edits act at the playhead (Split, Paste, Add Marker; §1.3).
        if store.selection.isCursor {
            let p = playheadTime
            if abs(store.selection.start - p) > 1e-9 { store.selection.setCursor(p) }
        }
        do {
            try store.perform(name, coalesce: coalesce, body)
            return true
        } catch let e as EditError {
            toast(e.errorDescription ?? "That can't be done here", style: .warning)
            return false
        } catch {
            present(error, doing: name)
            return false
        }
    }
}
