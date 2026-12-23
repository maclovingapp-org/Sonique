import Foundation
import SoniqueDSP
import Testing
@testable import SoniqueScripting

private final class PassThrough: OfflineProcessor {
    func prepare(format: AudioFormatInfo, context: EffectContext) throws {}
    func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {}
}

@Suite struct EffectCommandTests {
    static let descriptor = EffectDescriptor(
        id: "testFilter", name: "Test Filter", category: .eqFilters, summary: "A filter for tests.",
        params: [
            ParamSpec("cutoff", "Cutoff Frequency", .number(min: 20, max: 20_000, default: 1_000, unit: .hertz, scale: .logarithmic)),
            ParamSpec("order", "Order", .integer(min: 1, max: 8, default: 2)),
            ParamSpec("type", "Filter Type", .choice(options: ["Butterworth", "Chebyshev I", "Chebyshev II"], default: 0)),
            ParamSpec("bypass", "Bypass", .toggle(default: false)),
            ParamSpec("label", "Label", .text(default: "x")),
            ParamSpec("curve", "Curve", .curve(default: [CurvePoint(x: 100, y: 0)])),
        ],
        offline: { _ in PassThrough() }
    )

    @Test func descriptorBecomesCommand() {
        let c = EffectCommands.command(for: Self.descriptor)
        #expect(c.id == "effect.testFilter")
        #expect(c.category == "EQ and Filters")
        #expect(c.parameters.map(\.type) == [.number, .number, .choice, .bool, .string, .array])
        #expect(c.parameters[0].unit == "Hz" && c.parameters[0].minimum == 20 && c.parameters[0].maximum == 20_000)
        #expect(c.parameters[2].defaultValue == "Butterworth")
        #expect(c.parameters[5].defaultValue == [["x": 100, "y": 0]])
    }

    @Test func commandValuesBecomeEffectParameters() throws {
        let p = try EffectCommands.effectParameters([
            "Cutoff_Frequency": "50000", "order": 3.4, "filter type": "chebyshev ii", "bypass": true,
            "label": 12, "curve": [["x": 1, "y": 2], [3, 4]],
        ], for: Self.descriptor)
        #expect(p.number("cutoff") == 20_000)     // clamped
        #expect(p.int("order") == 3)
        #expect(p.int("type") == 2)
        #expect(p.bool("bypass"))
        #expect(p.text("label") == "12")
        #expect(p.curve("curve") == [CurvePoint(x: 1, y: 2), CurvePoint(x: 3, y: 4)])
        let defaults = try EffectCommands.effectParameters([:], for: Self.descriptor)
        #expect(defaults.number("cutoff") == 1_000)
        #expect(throws: ScriptHostError.self) { try EffectCommands.effectParameters(["type": "Elliptic"], for: Self.descriptor) }
        #expect(throws: ScriptHostError.self) { try EffectCommands.effectParameters(["cutoff": "loud"], for: Self.descriptor) }
    }

    @Test func resolverMatchesNamesAndCoercesTypes() {
        let info = EffectCommands.command(for: Self.descriptor)
        let r = ParameterResolver.resolve(["CUTOFF": "250", "Filter Type": 1, "bypass": "yes", "extra": 1, "order": 2], for: info)
        #expect(r == ["cutoff": 250, "type": "Chebyshev I", "bypass": true, "extra": 1, "order": 2])
        #expect(ParameterResolver.resolve(["a": 1], for: nil) == ["a": 1])
        // An exact id wins over a fuzzy duplicate.
        #expect(ParameterResolver.resolve(["cutoff": 100, "Cut-off": 200], for: info)["cutoff"] == 100)
    }

    @Test func coreCatalogIsConsistent() {
        let ids = CoreCommandCatalog.allEntries.map(\.info.id)
        #expect(Set(ids).count == ids.count)
        #expect(CoreCommandCatalog.commands.allSatisfy { !$0.id.hasPrefix(CoreCommandID.effectPrefix) })
        #expect(CoreCommandCatalog.canonicalEffects.allSatisfy { $0.id.hasPrefix(CoreCommandID.effectPrefix) })
        for m in BuiltInMacros.all { for s in m.steps { #expect(CoreCommandCatalog.info(for: s.commandID) != nil) } }
        for rule in AudacityCommandMap.rules { #expect(CoreCommandCatalog.info(for: rule.target) != nil, "\(rule.target)") }
        #expect(CoreCommandID.effect("normalize") == CoreCommandID.normalize)
        #expect(CoreCommandID.effect("effect.normalize") == CoreCommandID.normalize)
    }
}

@MainActor @Suite struct PreferencesAndDocumentTests {
    @Test func preferencesPersist() throws {
        let suite = "SoniqueScriptingTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = ScriptingPreferences(defaults: defaults)
        #expect(prefs.runtimeOptions(appVersion: "1").timeLimit == nil)
        prefs.scriptTimeLimitSeconds = 2.5
        prefs.macroOutputFormat = "flac"
        prefs.macroStopOnError = false
        let again = ScriptingPreferences(defaults: defaults)
        #expect(again.scriptTimeLimitSeconds == 2.5)
        #expect(again.runtimeOptions(appVersion: "1.2").timeLimit == .milliseconds(2_500))
        #expect(again.batchOptions(outputFolder: URL(fileURLWithPath: "/tmp")).format == "flac")
        #expect(!again.runOptions.stopOnError)
        again.resetToDefaults()
        #expect(again.macroOutputFormat == "mp3")
        #expect(ScriptingPreferences(defaults: defaults).scriptTimeLimitSeconds == 0)
    }

    @Test func scriptDocumentsLoadAndSave() throws {
        let dir = try temporaryDirectory()
        var doc = ScriptDocument.untitled("My Script")
        #expect(ScriptRuntime.checkSyntax(doc.source) == nil)
        let url = try doc.save(to: dir.appending(path: "My Script"))
        #expect(url.lastPathComponent == "My Script.sonique.js")
        #expect(ScriptDocument.isScriptFile(url))
        let loaded = try ScriptDocument.load(from: url)
        #expect(loaded.name == "My Script")
        #expect(loaded.source == doc.source)
    }
}
