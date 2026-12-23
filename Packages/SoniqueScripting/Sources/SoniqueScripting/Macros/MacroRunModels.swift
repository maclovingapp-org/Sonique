import Foundation

/// Options for running a macro on the current project.
public struct MacroRunOptions: Sendable, Hashable {
    /// Stop at the first failing step (remaining steps are reported as skipped).
    public var stopOnError: Bool

    public init(stopOnError: Bool = true) { self.stopOnError = stopOnError }
}

/// Options for applying a macro to files ("Apply to Files…").
public struct MacroBatchOptions: Sendable, Hashable {
    /// Folder that receives the processed files (the app obtains access with an open panel).
    public var outputFolder: URL
    /// Format used when the macro has no export step, and for export steps without a format.
    public var format: String
    /// Output file name without extension. Tokens: `{name}` input name, `{macro}` macro name,
    /// `{index}` 1-based file number (zero padded), `{format}` the extension.
    public var fileNameTemplate: String
    /// Extra `ExportOptionKey` options for every export.
    public var exportOptions: [String: CommandValue]
    /// Stop a file's steps at its first failure (the batch continues with the next file).
    public var stopOnError: Bool
    /// Replace existing output files instead of choosing "name 2.ext".
    public var overwrite: Bool

    public init(outputFolder: URL, format: String = "wav", fileNameTemplate: String = "{name}",
                exportOptions: [String: CommandValue] = [:], stopOnError: Bool = true, overwrite: Bool = false) {
        self.outputFolder = outputFolder
        self.format = format
        self.fileNameTemplate = fileNameTemplate
        self.exportOptions = exportOptions
        self.stopOnError = stopOnError
        self.overwrite = overwrite
    }
}

/// The state of one macro step.
public enum MacroStepStatus: Sendable, Hashable {
    case pending
    case running
    case succeeded(CommandValue)
    case failed(String)
    case skipped(String)
    case cancelled

    public var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// The outcome of one step.
public struct MacroStepResult: Sendable, Hashable, Identifiable {
    /// The step's id.
    public var id: UUID
    public var index: Int
    public var commandID: String
    public var status: MacroStepStatus
}

/// The outcome of running a macro once (on the current project or on one file).
public struct MacroRunReport: Sendable, Hashable {
    public var macroName: String
    /// Input file for batch runs.
    public var file: URL?
    /// Exported file for batch runs.
    public var output: URL?
    public var results: [MacroStepResult]
    public var wasCancelled: Bool
    /// A failure outside the steps (opening or exporting the file).
    public var fileError: String?

    public var failures: [MacroStepResult] { results.filter { $0.status.isFailure } }
    public var succeeded: Bool { !wasCancelled && fileError == nil && failures.isEmpty }
}

/// The outcome of "Apply to Files…".
public struct MacroBatchReport: Sendable, Hashable {
    public var files: [MacroRunReport]
    public var wasCancelled: Bool
    public var succeededCount: Int { files.filter(\.succeeded).count }
}

/// Live progress for the Macro Manager's progress bar.
public struct MacroProgress: Sendable, Hashable {
    public var stepIndex = 0
    public var stepCount = 0
    public var fileIndex = 0
    public var fileCount = 0
    public var currentFile: URL?
    public var currentStepName: String?

    public init() {}

    /// Overall completion 0…1 across files and steps.
    public var fraction: Double {
        let perFile = stepCount > 0 ? Double(stepIndex) / Double(stepCount) : 0
        guard fileCount > 0 else { return perFile }
        return min(1, (Double(fileIndex) + perFile) / Double(fileCount))
    }
}
