import Foundation
import Testing
@testable import SoniqueScripting

@MainActor @Suite struct MacroRunnerTests {
    let host = MockHost()

    init() {
        host.rate = 1_000
        host.addAudioTrack(name: "A", channels: [[Float](repeating: 0.1, count: 10_000)])
    }

    @Test func fadeEndsRunsExpectedCommands() async {
        let runner = MacroRunner(host: host)
        let report = await runner.run(BuiltInMacros.fadeEnds)
        #expect(report.succeeded)
        #expect(host.executedIDs == [CoreCommandID.selectRange, CoreCommandID.fadeIn, CoreCommandID.selectRange, CoreCommandID.fadeOut])
        #expect(host.executed[0].params == ["start": 0, "end": 1, "relativeTo": "projectStart"])
        #expect(host.executed[2].params == ["start": -1, "end": 0, "relativeTo": "projectEnd"])
        // The mock resolves projectEnd-relative times: the last second of a 10 s project.
        #expect(host.selection.start == 9 && host.selection.end == 10)
        #expect(runner.progress.fraction == 1)
        #expect(host.logs.last?.contains("finished") == true)
    }

    @Test func mp3ConversionOnCurrentProject() async {
        let report = await MacroRunner(host: host).run(BuiltInMacros.mp3Conversion)
        #expect(report.succeeded)
        #expect(host.executedIDs == [CoreCommandID.selectAll, CoreCommandID.normalize, CoreCommandID.exportAudio])
        #expect(host.executed[1].params["peakLevel"] == -1)
        #expect(host.executed[2].params["format"] == "mp3")
    }

    @Test func perStepErrorsStopOrContinue() async {
        host.failing = [CoreCommandID.normalize]
        let macro = Macro(name: "M", steps: [
            MacroStep(commandID: CoreCommandID.selectAll),
            MacroStep(commandID: CoreCommandID.normalize),
            MacroStep(commandID: CoreCommandID.reverse, enabled: false),
            MacroStep(commandID: "effect.doesNotExist"),
            MacroStep(commandID: CoreCommandID.fadeIn),
        ])
        let runner = MacroRunner(host: host)
        let stopped = await runner.run(macro)
        #expect(!stopped.succeeded)
        #expect(stopped.failures.map(\.index) == [1])
        guard case let .skipped(reason) = stopped.results[4].status else {
            Issue.record("expected skipped")
            return
        }
        #expect(reason.contains("step 2"))
        #expect(host.executedIDs == [CoreCommandID.selectAll, CoreCommandID.normalize])

        host.executed = []
        let continued = await runner.run(macro, options: MacroRunOptions(stopOnError: false))
        #expect(continued.failures.map(\.index) == [1, 3])
        #expect(continued.results[2].status == .skipped("Step is disabled."))
        if case let .failed(message) = continued.results[3].status { #expect(message.contains("effect.doesNotExist")) }
        #expect(continued.results[4].status == .succeeded(.null))
        #expect(host.executedIDs == [CoreCommandID.selectAll, CoreCommandID.normalize, CoreCommandID.fadeIn])
    }

    @Test func cancellationStopsRemainingSteps() async throws {
        host.executeDelay = .seconds(20)
        let runner = MacroRunner(host: host)
        async let report = runner.run(BuiltInMacros.fadeEnds)
        try await Task.sleep(for: .milliseconds(100))
        #expect(runner.isRunning)
        runner.cancel()
        let r = await report
        #expect(r.wasCancelled)
        #expect(!r.succeeded)
        #expect(r.results.allSatisfy { $0.status == .cancelled })
        #expect(host.executed.count == 1)
        #expect(!runner.isRunning)
    }

    @Test func applyToFilesExportsIntoOutputFolder() async throws {
        let out = try temporaryDirectory()
        try Data().write(to: out.appending(path: "a.mp3"))   // forces a unique name
        let files = [URL(fileURLWithPath: "/in/a.wav"), URL(fileURLWithPath: "/in/broken.wav"), URL(fileURLWithPath: "/in/b.flac")]
        let runner = MacroRunner(host: host)
        let batch = await runner.apply(BuiltInMacros.mp3Conversion, toFiles: files,
                                       options: MacroBatchOptions(outputFolder: out, format: "wav", exportOptions: ["bitRate": 192]))
        #expect(batch.files.count == 3)
        #expect(batch.succeededCount == 2)
        #expect(batch.files[1].fileError?.contains("broken.wav") == true)
        #expect(host.opened.map(\.lastPathComponent) == ["a.wav", "b.flac"])
        // Export steps inside the macro write to the output folder (in their own format).
        #expect(host.exported.map(\.url.lastPathComponent) == ["a 2.mp3", "b.mp3"])
        #expect(host.exported.allSatisfy { $0.format == "mp3" && $0.options["bitRate"] == 192 })
        #expect(!host.executedIDs.contains(CoreCommandID.exportAudio))
        #expect(runner.progress.fraction == 1)
    }

    @Test func applyToFilesAddsExportWhenMacroHasNone() async throws {
        let out = try temporaryDirectory()
        let runner = MacroRunner(host: host)
        let batch = await runner.apply(BuiltInMacros.fadeEnds, toFiles: [URL(fileURLWithPath: "/in/voice.aiff")],
                                       options: MacroBatchOptions(outputFolder: out, format: "flac", fileNameTemplate: "{index} {name} ({macro})"))
        #expect(batch.succeededCount == 1)
        #expect(host.exported.map(\.url.lastPathComponent) == ["1 voice (Fade Ends).flac"])
        #expect(host.exported.first?.format == "flac")
    }
}
