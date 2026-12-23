import Foundation
import Observation
import os

/// Runs macros against the current project, or applies them to a list of files.
///
/// Each step's parameters are matched to the command's declared parameters (`ParameterResolver`)
/// and executed through `ScriptHost.execute`. Steps report individually (`stepResults`), so the
/// Macro Manager can show which step failed and why. `cancel()` stops before the next step and
/// cancels the running step's task (hosts should honour `Task.isCancelled` in long operations).
@MainActor @Observable public final class MacroRunner {
    public private(set) var isRunning = false
    public private(set) var progress = MacroProgress()
    /// Live per-step status of the macro currently running (or the last one run).
    public private(set) var stepResults: [MacroStepResult] = []

    @ObservationIgnored private let host: any ScriptHost
    @ObservationIgnored private var cancelRequested = false
    @ObservationIgnored private var currentTask: Task<CommandValue, any Error>?
    @ObservationIgnored private let logger = Logger(subsystem: "com.macloving.sonique", category: "Macros")
    @ObservationIgnored private let signposter = OSSignposter(subsystem: "com.macloving.sonique", category: "Macros")

    public init(host: any ScriptHost) { self.host = host }

    /// Requests cancellation of the running macro or batch.
    public func cancel() {
        guard isRunning else { return }
        cancelRequested = true
        currentTask?.cancel()
    }

    /// Runs `macro` on the current project.
    public func run(_ macro: Macro, options: MacroRunOptions = MacroRunOptions()) async -> MacroRunReport {
        guard begin() else { return busyReport(macro) }
        defer { end() }
        progress = MacroProgress()
        let report = await runSteps(of: macro, stopOnError: options.stopOnError, batch: nil)
        summarize(report)
        return report
    }

    /// Opens each file, runs the steps, and exports the result into `options.outputFolder`.
    ///
    /// Export steps inside the macro write to the output file instead of their own path; a macro
    /// without an export step is followed by an export in `options.format`.
    public func apply(_ macro: Macro, toFiles files: [URL], options: MacroBatchOptions) async -> MacroBatchReport {
        guard begin() else { return MacroBatchReport(files: [], wasCancelled: false) }
        defer { end() }
        var progress = MacroProgress()
        progress.fileCount = files.count
        self.progress = progress
        var reports = [MacroRunReport]()
        let state = signposter.beginInterval("Apply macro to files", "\(files.count) files")
        defer { signposter.endInterval("Apply macro to files", state) }
        for (index, file) in files.enumerated() {
            if cancelRequested { break }
            self.progress.fileIndex = index
            self.progress.currentFile = file
            var report = MacroRunReport(macroName: macro.name, file: file, results: [], wasCancelled: false)
            do {
                try await host.openFile(file)
            } catch {
                report.fileError = "Could not open \(file.lastPathComponent): \(error.localizedDescription)"
                reports.append(report)
                continue
            }
            let target = outputURL(for: file, index: index, count: files.count, macro: macro, options: options)
            let batch = BatchContext(output: target, options: options) { [unowned self] format in
                outputURL(for: file, index: index, count: files.count, macro: macro, options: options, format: format)
            }
            report = await runSteps(of: macro, stopOnError: options.stopOnError, batch: batch)
            report.file = file
            report.output = batch.exported ?? target
            if report.succeeded, batch.exported == nil {
                do {
                    try await host.exportFile(target, format: options.format, options: options.exportOptions)
                } catch {
                    report.fileError = "Could not export \(target.lastPathComponent): \(error.localizedDescription)"
                }
            }
            summarize(report)
            reports.append(report)
        }
        self.progress.fileIndex = files.count
        return MacroBatchReport(files: reports, wasCancelled: cancelRequested)
    }

    /// The output file for input `file` (unique unless `options.overwrite`).
    public func outputURL(for file: URL, index: Int, count: Int, macro: Macro, options: MacroBatchOptions) -> URL {
        outputURL(for: file, index: index, count: count, macro: macro, options: options, format: options.format)
    }

    func outputURL(for file: URL, index: Int, count: Int, macro: Macro, options: MacroBatchOptions, format: String) -> URL {
        let width = String(max(count, 1)).count
        let number = String(index + 1)
        let padded = String(repeating: "0", count: max(0, width - number.count)) + number
        var name = options.fileNameTemplate
            .replacingOccurrences(of: "{name}", with: file.deletingPathExtension().lastPathComponent)
            .replacingOccurrences(of: "{macro}", with: macro.name)
            .replacingOccurrences(of: "{index}", with: padded)
            .replacingOccurrences(of: "{format}", with: format)
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if name.trimmingCharacters(in: .whitespaces).isEmpty { name = file.deletingPathExtension().lastPathComponent }
        let ext = format.lowercased()
        var url = options.outputFolder.appending(path: name + "." + ext, directoryHint: .notDirectory)
        guard !options.overwrite else { return url }
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = options.outputFolder.appending(path: "\(name) \(n).\(ext)", directoryHint: .notDirectory)
            n += 1
        }
        return url
    }

    // MARK: Private

    private final class BatchContext {
        let output: URL
        let options: MacroBatchOptions
        /// Output URL for another format (export steps may choose their own).
        let outputForFormat: (String) -> URL
        var exported: URL?
        init(output: URL, options: MacroBatchOptions, outputForFormat: @escaping (String) -> URL) {
            self.output = output
            self.options = options
            self.outputForFormat = outputForFormat
        }
    }

    private func begin() -> Bool {
        guard !isRunning else { return false }
        isRunning = true
        cancelRequested = false
        return true
    }

    private func end() {
        isRunning = false
        currentTask = nil
        progress.currentStepName = nil
    }

    private func busyReport(_ macro: Macro) -> MacroRunReport {
        MacroRunReport(macroName: macro.name, results: [], wasCancelled: false, fileError: "Another macro is already running.")
    }

    private func runSteps(of macro: Macro, stopOnError: Bool, batch: BatchContext?) async -> MacroRunReport {
        let commands = Dictionary(host.commands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        stepResults = macro.steps.enumerated().map { MacroStepResult(id: $1.id, index: $0, commandID: $1.commandID, status: .pending) }
        progress.stepCount = macro.steps.count
        progress.stepIndex = 0
        var halted: String?
        for (i, step) in macro.steps.enumerated() {
            progress.stepIndex = i
            if cancelRequested {
                stepResults[i].status = .cancelled
                continue
            }
            if let halted {
                stepResults[i].status = .skipped(halted)
                continue
            }
            guard step.enabled else {
                stepResults[i].status = .skipped("Step is disabled.")
                continue
            }
            let info = commands[step.commandID]
            progress.currentStepName = info?.name ?? step.commandID
            stepResults[i].status = .running
            do {
                let value = try await execute(step, info: info, known: !commands.isEmpty, batch: batch)
                stepResults[i].status = cancelRequested ? .cancelled : .succeeded(value)
            } catch {
                if cancelRequested || error is CancellationError {
                    stepResults[i].status = .cancelled
                } else {
                    stepResults[i].status = .failed(error.localizedDescription)
                    if stopOnError { halted = "Skipped because step \(i + 1) failed." }
                }
            }
        }
        progress.stepIndex = macro.steps.count
        return MacroRunReport(macroName: macro.name, results: stepResults, wasCancelled: cancelRequested)
    }

    private func execute(_ step: MacroStep, info: CommandInfo?, known: Bool, batch: BatchContext?) async throws -> CommandValue {
        if let batch, step.commandID == CoreCommandID.exportAudio {
            var options = batch.options.exportOptions
            for (k, v) in step.parameters where k != "path" && k != "format" { options[k] = v }
            let format = step.parameters["format"]?.stringValue ?? batch.options.format
            let output = format.lowercased() == batch.output.pathExtension.lowercased() ? batch.output : batch.outputForFormat(format)
            try await host.exportFile(output, format: format, options: options)
            batch.exported = output
            return .string(output.path)
        }
        guard info != nil || !known else { throw ScriptHostError.unknownCommand(step.commandID) }
        let params = ParameterResolver.resolve(step.parameters, for: info)
        let host = self.host
        let task = Task { @MainActor in try await host.execute(step.commandID, params) }
        currentTask = task
        defer { currentTask = nil }
        return try await task.value
    }

    private func summarize(_ report: MacroRunReport) {
        let what = report.file.map { " on \($0.lastPathComponent)" } ?? ""
        let message: String
        if report.wasCancelled {
            message = "Macro “\(report.macroName)”\(what) was cancelled."
        } else if let fileError = report.fileError {
            message = "Macro “\(report.macroName)”\(what) failed: \(fileError)"
        } else if let failure = report.failures.first, case let .failed(reason) = failure.status {
            message = "Macro “\(report.macroName)”\(what) failed at step \(failure.index + 1) (\(failure.commandID)): \(reason)"
        } else {
            message = "Macro “\(report.macroName)”\(what) finished (\(report.results.count) steps)."
        }
        logger.info("\(message, privacy: .public)")
        host.log(message)
    }
}
