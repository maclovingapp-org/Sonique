import Foundation
import Observation

/// The model behind Settings ▸ Macros and Settings ▸ Scripting, persisted in `UserDefaults`.
///
/// Every property writes through immediately. The views bind to it directly; the app feeds
/// `runtimeOptions` into `ScriptRuntime.options` and `batchOptions(outputFolder:)` into
/// "Apply Macro to Files…".
@MainActor @Observable public final class ScriptingPreferences {
    // MARK: Scripting

    /// Stop scripts automatically after this many seconds (0 = never).
    public var scriptTimeLimitSeconds: Double { didSet { save(Key.timeLimit, scriptTimeLimitSeconds) } }
    /// Show the console window whenever a script starts.
    public var showConsoleOnRun: Bool { didSet { save(Key.showConsole, showConsoleOnRun) } }
    /// Clear the transcript before each script run.
    public var clearConsoleOnRun: Bool { didSet { save(Key.clearConsole, clearConsoleOnRun) } }
    /// Ask before running a `.sonique.js` file opened from Finder or dragged in.
    public var confirmBeforeRunningFiles: Bool { didSet { save(Key.confirmFiles, confirmBeforeRunningFiles) } }
    /// Maximum transcript lines kept.
    public var consoleLineLimit: Int { didSet { save(Key.lineLimit, consoleLineLimit) } }
    /// Console font size in points.
    public var consoleFontSize: Double { didSet { save(Key.fontSize, consoleFontSize) } }
    /// Allow Safari Web Inspector to debug scripts (Develop menu).
    public var allowWebInspector: Bool { didSet { save(Key.inspector, allowWebInspector) } }
    /// Security-scoped bookmark of the user's scripts folder (Scripting ▸ Open Scripts Folder).
    public var scriptsFolderBookmark: Data? { didSet { save(Key.scriptsFolder, scriptsFolderBookmark) } }

    // MARK: Macros

    /// Security-scoped bookmark of the default "Apply to Files" output folder.
    public var macroOutputFolderBookmark: Data? { didSet { save(Key.outputFolder, macroOutputFolderBookmark) } }
    /// Format used when a macro applied to files has no export step.
    public var macroOutputFormat: String { didSet { save(Key.outputFormat, macroOutputFormat) } }
    /// Output file name template (`{name}`, `{macro}`, `{index}`, `{format}`).
    public var macroFileNameTemplate: String { didSet { save(Key.nameTemplate, macroFileNameTemplate) } }
    /// Stop a macro at its first failing step.
    public var macroStopOnError: Bool { didSet { save(Key.stopOnError, macroStopOnError) } }
    /// Overwrite existing files when applying macros to files.
    public var macroOverwriteExisting: Bool { didSet { save(Key.overwrite, macroOverwriteExisting) } }
    /// Show a macro's steps with their parameters in the Apply Macro palette.
    public var showMacroStepDetails: Bool { didSet { save(Key.stepDetails, showMacroStepDetails) } }

    @ObservationIgnored private let defaults: UserDefaults

    /// Formats offered in the Macros pane.
    public static let outputFormats = ["wav", "aiff", "caf", "flac", "alac", "m4a", "mp3", "ogg", "opus"]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        scriptTimeLimitSeconds = defaults.object(forKey: Key.timeLimit) as? Double ?? 0
        showConsoleOnRun = defaults.object(forKey: Key.showConsole) as? Bool ?? true
        clearConsoleOnRun = defaults.object(forKey: Key.clearConsole) as? Bool ?? false
        confirmBeforeRunningFiles = defaults.object(forKey: Key.confirmFiles) as? Bool ?? true
        consoleLineLimit = defaults.object(forKey: Key.lineLimit) as? Int ?? 5_000
        consoleFontSize = defaults.object(forKey: Key.fontSize) as? Double ?? 12
        allowWebInspector = defaults.object(forKey: Key.inspector) as? Bool ?? false
        scriptsFolderBookmark = defaults.data(forKey: Key.scriptsFolder)
        macroOutputFolderBookmark = defaults.data(forKey: Key.outputFolder)
        macroOutputFormat = defaults.string(forKey: Key.outputFormat) ?? "mp3"
        macroFileNameTemplate = defaults.string(forKey: Key.nameTemplate) ?? "{name}"
        macroStopOnError = defaults.object(forKey: Key.stopOnError) as? Bool ?? true
        macroOverwriteExisting = defaults.object(forKey: Key.overwrite) as? Bool ?? false
        showMacroStepDetails = defaults.object(forKey: Key.stepDetails) as? Bool ?? true
    }

    /// Options for `ScriptRuntime`.
    public func runtimeOptions(appVersion: String) -> ScriptRuntime.Options {
        ScriptRuntime.Options(
            timeLimit: scriptTimeLimitSeconds > 0 ? .milliseconds(Int64(scriptTimeLimitSeconds * 1000)) : nil,
            appVersion: appVersion,
            isInspectable: allowWebInspector
        )
    }

    /// Options for "Apply Macro to Files…" into `outputFolder`.
    public func batchOptions(outputFolder: URL) -> MacroBatchOptions {
        MacroBatchOptions(outputFolder: outputFolder, format: macroOutputFormat, fileNameTemplate: macroFileNameTemplate,
                          stopOnError: macroStopOnError, overwrite: macroOverwriteExisting)
    }

    /// Options for running a macro on the current project.
    public var runOptions: MacroRunOptions { MacroRunOptions(stopOnError: macroStopOnError) }

    /// Restores every setting in both panes to its default.
    public func resetToDefaults() {
        for key in Key.all { defaults.removeObject(forKey: key) }
        let fresh = ScriptingPreferences(defaults: defaults)
        scriptTimeLimitSeconds = fresh.scriptTimeLimitSeconds
        showConsoleOnRun = fresh.showConsoleOnRun
        clearConsoleOnRun = fresh.clearConsoleOnRun
        confirmBeforeRunningFiles = fresh.confirmBeforeRunningFiles
        consoleLineLimit = fresh.consoleLineLimit
        consoleFontSize = fresh.consoleFontSize
        allowWebInspector = fresh.allowWebInspector
        scriptsFolderBookmark = nil
        macroOutputFolderBookmark = nil
        macroOutputFormat = fresh.macroOutputFormat
        macroFileNameTemplate = fresh.macroFileNameTemplate
        macroStopOnError = fresh.macroStopOnError
        macroOverwriteExisting = fresh.macroOverwriteExisting
        showMacroStepDetails = fresh.showMacroStepDetails
    }

    private func save(_ key: String, _ value: Any?) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    private enum Key {
        static let timeLimit = "Scripting.timeLimitSeconds"
        static let showConsole = "Scripting.showConsoleOnRun"
        static let clearConsole = "Scripting.clearConsoleOnRun"
        static let confirmFiles = "Scripting.confirmBeforeRunningFiles"
        static let lineLimit = "Scripting.consoleLineLimit"
        static let fontSize = "Scripting.consoleFontSize"
        static let inspector = "Scripting.allowWebInspector"
        static let scriptsFolder = "Scripting.scriptsFolderBookmark"
        static let outputFolder = "Macros.outputFolderBookmark"
        static let outputFormat = "Macros.outputFormat"
        static let nameTemplate = "Macros.fileNameTemplate"
        static let stopOnError = "Macros.stopOnError"
        static let overwrite = "Macros.overwriteExisting"
        static let stepDetails = "Macros.showStepDetails"
        static let all = [timeLimit, showConsole, clearConsole, confirmFiles, lineLimit, fontSize, inspector, scriptsFolder,
                          outputFolder, outputFormat, nameTemplate, stopOnError, overwrite, stepDetails]
    }
}
