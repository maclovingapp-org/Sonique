import AudioToolbox
import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniquePlugins

@Suite struct StateAndPresetTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "SoniquePresets-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @Test func parameterSetGetRoundTrip() async throws {
        guard let host = await Fixtures.load(Fixtures.delay) else { return }
        var p = EffectParameters()
        p.set("0", 25)      // Dry/Wet mix, %
        p.set("1", 0.25)    // Delay time, s
        p.set("2", 500)     // Feedback: out of range, clamped to 99.9
        p.set("9999", 1)    // Unknown address: ignored
        p.set("bogus", 1)   // Not an address: ignored
        host.apply(p)
        let read = host.currentParameters()
        #expect(abs(read.number("0") - 25) < 1e-4)
        #expect(abs(read.number("1") - 0.25) < 1e-4)
        #expect(abs(read.number("2") - 99.9) < 1e-3)
        #expect(read["9999"] == nil)

        host.resetParametersToDefaults()
        #expect(abs(host.currentParameters().number("1") - Double(host.defaultParameterValues[1] ?? -1)) < 1e-6)
    }

    @Test @MainActor func parameterModelTracksBothDirections() async throws {
        guard let host = await Fixtures.load(Fixtures.delay) else { return }
        let model = AudioUnitParameterModel(host: host)
        #expect(model.parameters.count == 4)
        let time = try #require(model.parameter(1))
        #expect(time.name == "Delay Time")
        #expect(time.unit == .seconds)
        #expect(time.minValue == 0.0001 && time.maxValue == 2)
        #expect(time.defaultValue == 1)
        #expect(time.isWritable)
        #expect(time.spec.id == "1")
        if case let .number(min, max, def, unit, _, _) = time.spec.kind {
            #expect(min == Double(time.minValue) && max == 2 && def == 1 && unit == .seconds)
        } else {
            Issue.record("Delay Time should map to a numeric spec")
        }

        // Editor → unit.
        model.setValue(0.5, for: 1)
        #expect(model.value(1) == 0.5)
        #expect(host.parameter(1)?.value == 0.5)
        model.setValue(50, for: 1)
        #expect(model.value(1) == 2, "clamped to max")
        #expect(!model.displayString(1).isEmpty)
        #expect(model.parse("0.75", for: 1) == 0.75)

        // Unit (plug-in UI / automation) → editor, via the parameter observer.
        host.parameter(0)?.setValue(12, originator: nil)
        for _ in 0..<200 where model.value(0) != 12 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.value(0) == 12)

        model.resetToDefaults()
        #expect(model.value(1) == 1)
        #expect(model.effectParameters.number("1") == 1)
        #expect(model.specs.count == 4)
    }

    @Test func documentStateRoundTripsThroughReference() async throws {
        guard let source = await Fixtures.load(Fixtures.delay) else { return }
        source.apply(EffectParameters(["1": .number(0.33), "2": .number(-20)]))
        let reference = source.makeReference()
        let data = try #require(reference.state)
        #expect(reference.name == "AUDelay")
        #expect(reference.manufacturerName == "Apple")

        // A project reopened later: a fresh instance restores the saved state.
        let restored = try await AudioUnitHost.load(reference)
        #expect(abs(restored.currentParameters().number("1") - 0.33) < 1e-4)
        #expect(abs(restored.currentParameters().number("2") + 20) < 1e-4)

        // fullState round trip on the same instance.
        let full = try #require(source.fullStateData())
        source.apply(EffectParameters(["1": .number(1.5)]))
        try source.restoreFullState(full)
        #expect(abs(source.currentParameters().number("1") - 0.33) < 1e-4)

        #expect(throws: AudioUnitHostError.self) { try source.restoreDocumentState(Data("not a plist".utf8)) }
        _ = data
    }

    @Test func aupresetWriteReadRoundTrip() async throws {
        guard let host = await Fixtures.load(Fixtures.lowpass) else { return }
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AudioUnitPresetStore(root: root)

        host.apply(EffectParameters([String(Fixtures.lowpassCutoff): .number(1_234), String(Fixtures.lowpassResonance): .number(6)]))
        let saved = try store.save(host, as: "Dark/Muffled")
        #expect(saved.url.path.hasSuffix("Apple/AULowpass/Dark-Muffled.aupreset"))
        let xml = try String(contentsOf: saved.url, encoding: .utf8)
        #expect(xml.hasPrefix("<?xml"))
        #expect(xml.contains("<key>name</key>"))
        let state = try AUPresetFile.state(from: try Data(contentsOf: saved.url))
        #expect(AUPresetFile.componentID(in: state) == Fixtures.lowpass)
        #expect(AUPresetFile.name(in: state) == "Dark/Muffled")

        host.apply(EffectParameters([String(Fixtures.lowpassCutoff): .number(15_000), String(Fixtures.lowpassResonance): .number(0)]))
        #expect(store.presets(for: host).map(\.name) == ["Dark-Muffled"])
        try store.load(saved, into: host)
        #expect(abs(host.currentParameters().number(String(Fixtures.lowpassCutoff)) - 1_234) < 0.01)
        #expect(abs(host.currentParameters().number(String(Fixtures.lowpassResonance)) - 6) < 0.01)

        // Export to / import from arbitrary panel URLs; install copies into the preset folder.
        let exported = root.appending(path: "Elsewhere/Export.aupreset")
        try FileManager.default.createDirectory(at: exported.deletingLastPathComponent(), withIntermediateDirectories: true)
        try host.exportPreset(named: "Shared", to: exported)
        host.apply(EffectParameters([String(Fixtures.lowpassCutoff): .number(300)]))
        #expect(try host.importPreset(from: exported) == "Shared")
        #expect(abs(host.currentParameters().number(String(Fixtures.lowpassCutoff)) - 1_234) < 0.01)
        let installed = try store.install(presetAt: exported, for: host)
        #expect(store.presets(for: host).map(\.name).sorted() == ["Dark-Muffled", "Shared"])

        let renamed = try store.rename(installed, to: "Shared 2")
        #expect(FileManager.default.fileExists(atPath: renamed.url.path))
        #expect(!FileManager.default.fileExists(atPath: installed.url.path))
        try store.delete(renamed, moveToTrash: false)
        #expect(store.presets(for: host).map(\.name) == ["Dark-Muffled"])

        // A preset from another unit is rejected.
        guard let delay = await Fixtures.load(Fixtures.delay) else { return }
        let foreign = root.appending(path: "Delay.aupreset")
        try delay.exportPreset(named: "Delay", to: foreign)
        #expect(throws: AudioUnitHostError.self) { try host.importPreset(from: foreign) }
    }

    @Test func factoryPresetsListAndSelect() async throws {
        guard let host = await Fixtures.load(Fixtures.reverb) else { return }
        let presets = host.factoryPresets
        #expect(presets.count >= 5)
        let large = try #require(presets.first { $0.name == "Large Room" })
        #expect(host.selectFactoryPreset(number: large.number))
        #expect(host.currentPresetName == "Large Room")
        #expect(!host.selectFactoryPreset(number: 9_999))
    }

    @Test func standardPresetLocation() {
        let store = AudioUnitPresetStore.standard
        #expect(store.root.path.hasSuffix("Library/Audio/Presets"))
        if !AudioUnitPresetStore.isSandboxed {
            #expect(store.root.path.hasPrefix(AudioUnitPresetStore.realHomeDirectory.path))
            #expect(store.additionalRoots.isEmpty)
        }
        #expect(store.directory(manufacturer: "Apple", name: "AUDelay").path.hasSuffix("Presets/Apple/AUDelay"))
    }
}
