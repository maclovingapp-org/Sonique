import Foundation
import Testing
@testable import SoniqueScripting

func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "SoniqueScriptingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite struct MacroModelTests {
    @Test func macroJSONRoundTrip() throws {
        let macro = Macro(name: "Everything", steps: [
            MacroStep(commandID: CoreCommandID.selectRange, parameters: ["start": 0.5, "end": 2, "tracks": ["t1", "t2"]]),
            MacroStep(commandID: CoreCommandID.normalize, parameters: ["peakLevel": -1, "applyGain": true, "curve": [["x": 1, "y": 2]], "none": nil], enabled: false, note: "n"),
        ], shortcut: "⌥⌘1", comment: "c")
        let data = try macro.jsonData()
        let decoded = try Macro.decode(data)
        #expect(decoded == macro)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"format\" : 1"))
        #expect(text.contains("\"peakLevel\" : -1"))
        #expect(text.contains("\"applyGain\" : true"))
    }

    @Test func minimalHandWrittenJSONDecodes() throws {
        let json = #"{"name":"Hand","steps":[{"commandID":"effect.reverse"},{"commandID":"edit.split","enabled":false}]}"#
        let m = try Macro.decode(Data(json.utf8))
        #expect(m.name == "Hand")
        #expect(m.steps.map(\.commandID) == ["effect.reverse", "edit.split"])
        #expect(m.steps.map(\.enabled) == [true, false])
        #expect(throws: DecodingError.self) { try Macro.decode(Data(#"{"format":99,"name":"Future"}"#.utf8)) }
    }

    @Test func commandValueDecodingKeepsTypes() throws {
        let v = try JSONDecoder().decode(CommandValue.self, from: Data(#"[1, true, "s", null, {"a": [0]}, 2.5, false]"#.utf8))
        #expect(v == [1, true, "s", nil, ["a": [0]], 2.5, false])
        #expect(v[1]?.boolValue == true)
        #expect(v[0]?.boolValue == true)
        #expect(CommandValue.string("0.5").doubleValue == 0.5)
    }

    @Test func builtInsHaveStableIDs() {
        #expect(BuiltInMacros.all.count == 2)
        #expect(BuiltInMacros.fadeEnds.id == UUID(uuidString: "5E0A1F00-0000-4000-8000-00000000F4DE"))
        #expect(BuiltInMacros.mp3Conversion.id == UUID(uuidString: "5E0A1F00-0000-4000-8000-000000000393"))
        #expect(BuiltInMacros.fadeEnds.isBuiltIn)
    }
}

@MainActor @Suite struct MacroLibraryTests {
    @Test func crudPersistsAcrossInstances() throws {
        let dir = try temporaryDirectory()
        let lib = try MacroLibrary(directory: dir)
        #expect(lib.macros.map(\.name) == ["Fade Ends", "MP3 Conversion"])

        let a = try lib.create(name: "Podcast")
        _ = try lib.create(name: "Podcast")
        #expect(lib.macros.map(\.name).contains("Podcast 2"))
        try lib.insertStep(MacroStep(commandID: CoreCommandID.selectAll), in: a.id)
        try lib.insertStep(MacroStep(commandID: CoreCommandID.normalize), in: a.id)
        try lib.insertStep(MacroStep(commandID: CoreCommandID.fadeIn), in: a.id)
        try lib.moveSteps(in: a.id, fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(lib.macro(id: a.id)?.steps.map(\.commandID) == [CoreCommandID.fadeIn, CoreCommandID.selectAll, CoreCommandID.normalize])
        try lib.moveSteps(in: a.id, fromOffsets: IndexSet(integer: 0), toOffset: 3)
        #expect(lib.macro(id: a.id)?.steps.map(\.commandID) == [CoreCommandID.selectAll, CoreCommandID.normalize, CoreCommandID.fadeIn])
        try lib.removeSteps(in: a.id, atOffsets: IndexSet(integer: 1))
        try lib.rename(id: a.id, to: "Cleanup")
        let copy = try lib.duplicate(id: a.id)
        #expect(copy.name == "Cleanup copy")
        #expect(copy.steps.count == 2)
        #expect(copy.steps[0].id != lib.macro(id: a.id)?.steps[0].id)

        let reopened = try MacroLibrary(directory: dir)
        #expect(reopened.macros.map(\.name) == ["Fade Ends", "MP3 Conversion", "Cleanup", "Cleanup copy", "Podcast 2"])
        #expect(reopened.macro(id: a.id)?.steps.map(\.commandID) == [CoreCommandID.selectAll, CoreCommandID.fadeIn])

        try reopened.delete(id: copy.id)
        #expect(reopened.macro(id: copy.id) == nil)
        #expect(throws: MacroLibraryError.self) { try reopened.rename(id: a.id, to: "  ") }
    }

    @Test func shortcutsAreUniqueAndResolvable() throws {
        let lib = try MacroLibrary(directory: try temporaryDirectory())
        let m = try lib.create(name: "One")
        try lib.setShortcut(id: m.id, "⌥⌘1")
        #expect(lib.macro(forShortcut: "⌥⌘1")?.id == m.id)
        #expect(throws: MacroLibraryError.shortcutInUse(shortcut: "⌥⌘1", macro: "One")) {
            try lib.setShortcut(id: BuiltInMacros.fadeEnds.id, "⌥⌘1")
        }
        try lib.setShortcut(id: m.id, nil)
        try lib.setShortcut(id: BuiltInMacros.fadeEnds.id, "⌥⌘1")
        #expect(lib.macro(commandID: CoreCommandID.macro(BuiltInMacros.fadeEnds.id))?.shortcut == "⌥⌘1")
        #expect(lib.commandInfos.contains { $0.id == BuiltInMacros.fadeEnds.commandID && $0.category == "Macros" })
    }

    @Test func builtInsCanBeEditedAndRestored() throws {
        let dir = try temporaryDirectory()
        let lib = try MacroLibrary(directory: dir)
        var edited = BuiltInMacros.fadeEnds
        edited.steps.removeLast()
        try lib.update(edited)
        #expect(lib.isModifiedBuiltIn(edited.id))
        #expect(try MacroLibrary(directory: dir).macro(id: edited.id)?.steps.count == 3)
        try lib.restoreBuiltIn(id: edited.id)
        #expect(lib.macro(id: edited.id) == BuiltInMacros.fadeEnds)
        #expect(lib.macros.count == 2)
    }

    @Test func importExportAndCorruptFiles() throws {
        let dir = try temporaryDirectory()
        let lib = try MacroLibrary(directory: dir)
        let exportURL = dir.deletingLastPathComponent().appending(path: "exported-\(UUID().uuidString).json")
        try lib.exportMacro(id: BuiltInMacros.mp3Conversion.id, to: exportURL)
        let imported = try lib.importMacro(from: exportURL)
        #expect(imported.id != BuiltInMacros.mp3Conversion.id)
        #expect(imported.name == "MP3 Conversion 2")
        #expect(imported.steps.map(\.commandID) == BuiltInMacros.mp3Conversion.steps.map(\.commandID))

        let txt = dir.deletingLastPathComponent().appending(path: "Audacity Fade-\(UUID().uuidString).txt")
        try "FadeIn:\nFadeOut:\n".write(to: txt, atomically: true, encoding: .utf8)
        let fromAudacity = try lib.importMacro(from: txt)
        #expect(fromAudacity.steps.map(\.commandID) == [CoreCommandID.fadeIn, CoreCommandID.fadeOut])

        try Data("{ not json".utf8).write(to: dir.appending(path: "broken.json"))
        try lib.reload()
        #expect(lib.loadErrors.keys.contains("broken.json"))
        #expect(lib.macros.count == 4)
        #expect(throws: MacroLibraryError.self) { try lib.importMacro(from: dir.appending(path: "broken.json").deletingPathExtension().appendingPathExtension("wav")) }
    }
}
