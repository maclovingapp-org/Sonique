import Foundation

extension ScriptReference {
    static var referenceSections: [Section] { [projectInfo, coreCommands, canonicalEffects, macros, audacity, errors, examples] }

    static let projectInfo = Section(id: "project", title: "Project information", overview: """
    `sonique.project()` returns a snapshot; call it again after commands that change the project. \
    All times are in seconds.
    """, tables: [
        Table(headers: ["Field", "Type", "Meaning"], rows: [
            ["`name`", "string", "Project name."],
            ["`rate`", "number", "Project sample rate (Hz)."],
            ["`tempo`", "number", "Project tempo (BPM)."],
            ["`duration`", "number", "End of the last clip or label."],
            ["`selection`", "object", "`{ start, end, tracks: [trackId] }`."],
            ["`tracks`", "array", "Track objects, top to bottom."],
            ["`tracks[i].id`", "string", "Stable id used by every API taking a track."],
            ["`tracks[i].name`", "string", "Track name."],
            ["`tracks[i].kind`", "string", "\"audio\", \"label\" or \"time\"."],
            ["`tracks[i].channels`", "number", "1 or 2 for audio tracks, 0 otherwise."],
            ["`tracks[i].gain` / `pan`", "number", "Gain in dB, pan −1…1."],
            ["`tracks[i].mute` / `solo`", "boolean", "Mute and solo state."],
            ["`tracks[i].clips`", "array", "`{ id, name, start, end }` for each clip (audio tracks)."],
            ["`tracks[i].labels`", "array", "`{ id, start, end, text }` for each label (label tracks)."],
        ]),
    ])

    static var coreCommands: Section {
        Section(id: "core-commands", title: "Core commands", overview: """
        These commands are always available. Run them with `sonique.run(id, params)` or through the constants \
        in `sonique.core` (key column). Every menu command, effect and macro is also a command — \
        `sonique.commands()` lists them all.
        """, tables: [commandTable(CoreCommandCatalog.allEntries.filter { !$0.info.id.hasPrefix(CoreCommandID.effectPrefix) })])
    }

    static var canonicalEffects: Section {
        Section(id: "effect-commands", title: "Common effect commands", overview: """
        The effects below are the ones used by the built-in macros and the examples. Every other effect in the \
        Effect, Generate and Analyze menus is available the same way as `effect.<id>`; its parameters are \
        listed by `sonique.command(id)`.
        """, tables: [commandTable(CoreCommandCatalog.allEntries.filter { $0.info.id.hasPrefix(CoreCommandID.effectPrefix) })])
    }

    static func commandTable(_ entries: [CoreCommandCatalog.Entry]) -> Table {
        Table(headers: ["Command id", "`sonique.core` key", "Parameters", "Description"], rows: entries.map { e in
            let params = e.info.parameters.map { p -> String in
                var s = "`\(p.id)`"
                if let d = p.defaultValue { s += " = \(d.literal)" }
                if let u = p.unit { s += " \(u)" }
                return s
            }.joined(separator: ", ")
            return ["`\(e.info.id)`", "`\(e.key)`", params.isEmpty ? "—" : params, e.info.help]
        })
    }

    static let macros = Section(id: "macros", title: "Macros", overview: """
    Macros (Tools ▸ Macro Manager) are lists of commands with parameters — the same commands scripts use. \
    They can be applied to the current project, to a batch of files (**Apply to Files…**: each file is \
    opened, processed and exported to an output folder), run from the Command palette, or given a \
    keyboard shortcut. Built-in macros: **Fade Ends** (fade in the first and out the last second) and \
    **MP3 Conversion** (normalize to −1 dB, export MP3). Each macro is stored as JSON in \
    `~/Library/Application Support/Sonique/Macros` and can be exported and shared:

    ```json
    {
      "format" : 1,
      "name" : "Fade Ends",
      "steps" : [
        { "commandID" : "select.range", "parameters" : { "start" : 0, "end" : 1, "relativeTo" : "projectStart" }, "enabled" : true },
        { "commandID" : "effect.fadeIn", "parameters" : { }, "enabled" : true }
      ]
    }
    ```

    When a macro is applied to files, its export steps write into the output folder; if it has none, \
    each file is exported in the chosen format. Output names use the template tokens `{name}` (input \
    name), `{macro}`, `{index}` and `{format}`. Saved macros are commands too: \
    `sonique.run("macro.<uuid>")`.
    """)

    static var audacity: Section {
        Section(id: "audacity-macros", title: "Importing Audacity macros", overview: """
        Macro Manager ▸ Import accepts Audacity macro `.txt` files. Known commands and parameters are \
        translated (for example Amplify's linear `Ratio` becomes `gain` in dB and Change Pitch's \
        `Percentage` becomes `semitones`). Parameters without an equivalent are listed in the step's note; \
        unknown commands — including Nyquist Prompt — are imported as disabled steps with an explanation, \
        so nothing is lost. The translation table:
        """, tables: [Table(headers: ["Audacity command", "Sonique command"], rows: AudacityMacroImporter.mappingTable.map { ["`\($0.audacity)`", "`\($0.sonique)`"] })])
    }

    static let errors = Section(id: "errors", title: "Errors", overview: "Script failures are reported with a kind:", tables: [
        Table(headers: ["Kind", "When"], rows: [
            ["syntax", "The script does not parse; nothing ran. The line and column are shown."],
            ["exception", "An uncaught JavaScript exception, including command errors (unknown command, invalid parameter, missing track)."],
            ["cancelled", "Stop was pressed."],
            ["timeLimitExceeded", "The script ran longer than the limit in Settings ▸ Scripting."],
            ["busy", "Another script is still running."],
        ]),
    ])

    static var examples: Section {
        Section(id: "examples", title: "Example scripts", overview: "Open them from Scripting ▸ Examples; each is a complete, commented script.",
                tables: [Table(headers: ["Example", "What it does"], rows: ExampleScripts.all.map { ["**\($0.name)** (`\($0.fileName)`)", $0.summary] })])
    }
}
