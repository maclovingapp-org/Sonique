import Foundation
import Testing
@testable import SoniqueScripting

@MainActor @Suite struct ScriptRuntimeTests {
    let host = MockHost()

    func runtime(_ options: ScriptRuntime.Options = ScriptRuntime.Options()) -> ScriptRuntime {
        host.extraCommands = [CommandInfo(id: "test.echo", name: "Echo", category: "Test", help: "Returns its parameters.")]
        return ScriptRuntime(host: host, options: options)
    }

    @Test func dispatchMarshalsEveryValueKind() async throws {
        let rt = runtime()
        let result = try await rt.run("""
        sonique.run("test.echo", { n: 1.5, i: -3, s: "héllo", t: true, f: false, a: [1, "x", null, [2]], o: { k: { deep: 1 } }, z: null });
        """)
        #expect(result == .null)
        let call = try #require(host.executed.first)
        #expect(call.id == "test.echo")
        #expect(call.params["n"] == .number(1.5))
        #expect(call.params["i"] == .number(-3))
        #expect(call.params["s"] == .string("héllo"))
        #expect(call.params["t"] == .bool(true))
        #expect(call.params["f"] == .bool(false))
        #expect(call.params["a"] == .array([1, "x", .null, [2]]))
        #expect(call.params["o"] == .object(["k": ["deep": 1]]))
        #expect(call.params["z"] == .null)
    }

    @Test func resultsMarshalBackToJavaScript() async throws {
        let rt = runtime()
        let value = try await rt.run("""
        const id = sonique.tracks.add("audio", "Voice", 2);
        const p = sonique.project();
        const t = p.tracks.find(x => x.id === id);
        ({ id, name: t.name, channels: t.channels, isBool: typeof t.mute === "boolean", rate: p.rate, sel: Array.isArray(p.selection.tracks) });
        """)
        #expect(value["name"] == "Voice")
        #expect(value["channels"] == 2)
        #expect(value["isBool"] == true)
        #expect(value["rate"] == 48_000)
        #expect(value["sel"] == true)
        #expect(host.executed.first?.params["kind"] == "audio")
    }

    @Test func effectAndSelectHelpersUseCommandIDs() async throws {
        let rt = runtime()
        let id = host.addAudioTrack(name: "A", channels: [[0, 0]])
        try await rt.run("""
        sonique.select(1, 2.5, ["\(id)"]);
        sonique.effect("normalize", { PeakLevel: -2, remove_dc_offset: 1 });
        sonique.effect("effect.fadeIn");
        """)
        #expect(host.executedIDs == [CoreCommandID.selectRange, CoreCommandID.normalize, CoreCommandID.fadeIn])
        #expect(host.executed[0].params["tracks"] == .array([.string(id)]))
        // Loose keys are resolved against the declared parameters and coerced to their types.
        #expect(host.executed[1].params["peakLevel"] == .number(-2))
        #expect(host.executed[1].params["removeDCOffset"] == .bool(true))
    }

    @Test func unknownCommandThrowsIntoScript() async throws {
        let rt = runtime()
        let value = try await rt.run("""
        let message = "";
        try { sonique.run("nope.nothing"); } catch (e) { message = e.message; }
        message;
        """)
        #expect(value.stringValue?.contains("nope.nothing") == true)
        #expect(host.executed.isEmpty)
    }

    @Test func samplesRoundTripThroughFloat32Array() async throws {
        let rt = runtime()
        let n = 1_000_000
        let source = (0..<n).map { Float($0 % 1000) / 1000 }
        let id = host.addAudioTrack(name: "Big", channels: [source])
        let clock = ContinuousClock()
        let started = clock.now
        let value = try await rt.run("""
        const x = sonique.samples.read("\(id)", 0, 0, \(n));
        if (!(x instanceof Float32Array) || x.length !== \(n)) throw new Error("bad array");
        for (let i = 0; i < x.length; i++) x[i] = -x[i];
        sonique.samples.write("\(id)", 0, 0, x);
        x[999];
        """)
        let elapsed = clock.now - started
        #expect(value == .number(Double(-Float(999) / 1000)))
        let written = host.tracks[0].channels[0]
        #expect(written.count == n)
        #expect(written[123_456] == -source[123_456])
        #expect(written[n - 1] == -source[n - 1])
        // Release target is < 100 ms for the transfer; debug builds are several times slower.
        #expect(elapsed < .seconds(3))
    }

    @Test func largeTransferIsFast() async throws {
        let rt = runtime()
        let n = 1_000_000
        let id = host.addAudioTrack(name: "Big", channels: [[Float](repeating: 0.25, count: n)])
        _ = try await rt.run("1") // warm up the VM and the prelude
        let clock = ContinuousClock()
        let started = clock.now
        try await rt.run("""
        const x = sonique.samples.read("\(id)", 0, 0, \(n));
        sonique.samples.write("\(id)", 0, 0, x);
        """)
        let elapsed = clock.now - started
        #if DEBUG
        #expect(elapsed < .milliseconds(1_000))
        #else
        #expect(elapsed < .milliseconds(100))
        #endif
        #expect(host.tracks[0].channels[0][n / 2] == 0.25)
    }

    @Test func writeAcceptsSubarraysAndPlainArrays() async throws {
        let rt = runtime()
        let id = host.addAudioTrack(name: "S", channels: [[Float](repeating: 0, count: 8)])
        try await rt.run("""
        const big = new Float32Array([9, 1, 2, 3, 9]);
        sonique.samples.write("\(id)", 0, 0, big.subarray(1, 4));
        sonique.samples.write("\(id)", 0, 4 / 48000, [7, 8]);
        """)
        #expect(host.tracks[0].channels[0] == [1, 2, 3, 0, 7, 8, 0, 0])
    }

    @Test func consoleIsRoutedToTranscript() async throws {
        let rt = runtime()
        try await rt.run("""
        console.log("hello", 1, { a: [1, 2] });
        console.warn("careful");
        console.error("bad");
        print(new Float32Array([0.5, 0.25]));
        """)
        let lines = rt.console.entries.filter { $0.kind != .system }.map { "\($0.kind.rawValue):\($0.text)" }
        #expect(lines == ["log:hello 1 {a: [1, 2]}", "warn:careful", "error:bad", "log:Float32Array(2) [0.5, 0.25]"])
    }

    @Test func exceptionsReportUserLineNumbers() async throws {
        let rt = runtime()
        await #expect {
            try await rt.run("const a = 1;\nconst b = 2;\nnull.boom;\n", name: "Crash Test")
        } throws: { error in
            guard let e = error as? ScriptError else { return false }
            return e.kind == .exception && e.line == 3 && e.message.contains("TypeError")
        }
        // Errors raised inside the API (argument checks) still point at the calling line.
        await #expect {
            try await rt.run("\n\nsonique.select(\"x\", 1);\n")
        } throws: { error in
            (error as? ScriptError)?.line == 3
        }
        #expect(rt.lastError?.line == 3)
    }

    @Test func syntaxErrorsAreReportedWithoutRunning() async throws {
        let rt = runtime()
        let e = try #require(ScriptRuntime.checkSyntax("let x = 1;\nlet y = ;\n"))
        #expect(e.kind == .syntax)
        #expect(e.line == 2)
        #expect(ScriptRuntime.checkSyntax("let x = 1;") == nil)
        await #expect(throws: ScriptError.self) { try await rt.run("function (") }
        #expect(host.executed.isEmpty)
    }

    @Test func timeLimitTerminatesInfiniteLoop() async throws {
        #expect(ScriptRuntime.supportsPreemptiveStop)
        let rt = runtime(ScriptRuntime.Options(timeLimit: .milliseconds(300)))
        let clock = ContinuousClock()
        let started = clock.now
        await #expect {
            try await rt.run("while (true) {}")
        } throws: { error in
            (error as? ScriptError)?.kind == .timeLimitExceeded
        }
        #expect(clock.now - started < .seconds(5))
        #expect(rt.state == .idle)
        // The runtime is usable again afterwards.
        #expect(try await rt.run("6 * 7") == .number(42))
    }

    @Test func stopTerminatesRunningScript() async throws {
        let rt = runtime()
        async let outcome: Result<CommandValue, any Error> = {
            do { return .success(try await rt.run("let i = 0; while (true) { i++; }")) } catch { return .failure(error) }
        }()
        try await Task.sleep(for: .milliseconds(200))
        #expect(rt.isRunning)
        rt.stop()
        #expect(rt.state == .stopping)
        let result = await outcome
        guard case let .failure(error) = result else {
            Issue.record("script was not stopped")
            return
        }
        #expect((error as? ScriptError)?.kind == .cancelled)
        #expect(rt.state == .idle)
    }

    @Test func stopInterruptsSleepAndHostCalls() async throws {
        let rt = runtime()
        async let outcome: Result<CommandValue, any Error> = {
            do { return .success(try await rt.run("sleep(60000); 1")) } catch { return .failure(error) }
        }()
        try await Task.sleep(for: .milliseconds(150))
        rt.stop()
        if case let .failure(error) = await outcome {
            #expect((error as? ScriptError)?.kind == .cancelled)
        } else {
            Issue.record("sleep was not interrupted")
        }

        host.executeDelay = .seconds(30)
        async let second: Result<CommandValue, any Error> = {
            do { return .success(try await rt.run("sonique.selectAll(); 2")) } catch { return .failure(error) }
        }()
        try await Task.sleep(for: .milliseconds(150))
        rt.stop()
        if case let .failure(error) = await second {
            #expect((error as? ScriptError)?.kind == .cancelled)
        } else {
            Issue.record("host call was not interrupted")
        }
    }

    @Test func consoleContextPersistsBetweenLines() async throws {
        let rt = runtime()
        _ = await rt.evaluate("let counter = 40")
        let r = await rt.evaluate("counter += 2")
        #expect(try r.get() == .number(42))
        _ = await rt.evaluate("'text'")
        _ = await rt.evaluate("undefinedName")
        let kinds = rt.console.entries.map(\.kind)
        #expect(kinds == [.input, .result, .input, .result, .input, .result, .input, .error])
        #expect(rt.console.entries[3].text == "42")
        #expect(rt.console.entries[5].text == "\"text\"")
        #expect(rt.console.history == ["let counter = 40", "counter += 2", "'text'", "undefinedName"])
        #expect(rt.console.previousHistory() == "undefinedName")
        #expect(rt.console.previousHistory() == "'text'")
        #expect(rt.console.nextHistory() == "undefinedName")
        #expect(rt.console.nextHistory() == nil)
        rt.resetConsole()
        let after = await rt.evaluate("typeof counter")
        #expect(try after.get() == .string("undefined"))
    }

    @Test func runsUseFreshContexts() async throws {
        let rt = runtime()
        try await rt.run("const leaked = 1;")
        #expect(try await rt.run("typeof leaked") == .string("undefined"))
        #expect(try await rt.run("sonique.version") == .string(ScriptRuntime.apiVersion))
        #expect(try await rt.run("sonique.core.fadeIn") == .string(CoreCommandID.fadeIn))
    }

    @Test func exportAndOpenGoThroughHost() async throws {
        let rt = runtime()
        let path = try await rt.run("""
        sonique.open("/tmp/in.wav");
        sonique.export("/tmp/out", "mp3", { bitRate: 192 });
        """)
        #expect(host.opened.map(\.path) == ["/tmp/in.wav"])
        #expect(host.exported.first?.url.path == "/tmp/out.mp3")
        #expect(host.exported.first?.format == "mp3")
        #expect(host.exported.first?.options["bitRate"] == .number(192))
        #expect(path == .string("/tmp/out.mp3"))
    }

    @Test func concurrentRunIsRejected() async throws {
        let rt = runtime()
        async let first: Void = { _ = try? await rt.run("sleep(300)") }()
        try await Task.sleep(for: .milliseconds(50))
        await #expect { try await rt.run("1") } throws: { ($0 as? ScriptError)?.kind == .busy }
        await first
    }
}
