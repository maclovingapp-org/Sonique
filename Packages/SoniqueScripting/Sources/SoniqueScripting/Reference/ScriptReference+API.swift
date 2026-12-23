import Foundation

extension ScriptReference {
    typealias P = Parameter

    static let apiSections: [Section] = [gettingStarted, execution, core, selection, effects, labels, tracks, samples, files, console]

    static let gettingStarted = Section(id: "getting-started", title: "Getting started", overview: """
    A script is a plain JavaScript program. The `sonique` object is always available; every call is \
    synchronous (no `await` needed) and returns when Sonique has finished the operation. The value of \
    the last statement is shown when the script finishes.

    ```js
    // Fade in the first two seconds of every audio track, then report.
    const project = sonique.project();
    sonique.select(0, Math.min(2, project.duration));
    sonique.effect("fadeIn");
    console.log(`Faded ${project.tracks.filter(t => t.kind === "audio").length} track(s).`);
    ```

    Save scripts with the `.sonique.js` extension. **Scripting ▸ Examples** opens the bundled examples \
    (listed at the end of this reference); they are a good starting point for your own.
    """)

    static let execution = Section(id: "execution", title: "Execution, stopping and errors", overview: """
    - **Threading.** Scripts run on their own thread with their own JavaScript virtual machine, so \
    Sonique stays responsive. Each `sonique` call is carried out on the main thread, in order, exactly \
    like the equivalent menu command, and is undoable.
    - **Stop.** The console's Stop button ends a script at once — even a tight `while (true) {}` \
    loop — and also cancels the operation it is waiting for. Settings ▸ Scripting can stop scripts \
    automatically after a time limit.
    - **Fresh globals.** Each run of a script starts with fresh globals. Lines typed in the console \
    share one context until **Reset Console**.
    - **Errors.** An uncaught exception stops the script and is reported with its line number. \
    Errors from commands (for example an unknown effect id or an invalid parameter) are thrown as \
    JavaScript `Error`s you can catch with `try … catch`.
    - **Environment.** Standard ECMAScript built-ins (`Math`, `JSON`, `Map`, typed arrays, `Date`…) are \
    available. There is no DOM, no network access, no `setTimeout` (use `sleep`) and no file-system \
    API: use `sonique.open` / `sonique.export` and the file panels (`sonique.chooseFolder`).
    """)

    static let core = Section(id: "sonique", title: "The sonique object", overview: "Commands, project information and constants.", entries: [
        Entry("sonique.version", "Version of the scripting API (currently \"\(ScriptRuntime.apiVersion)\").", returns: "string"),
        Entry("sonique.appVersion", "Sonique's version string.", returns: "string"),
        Entry("sonique.run(commandID, params?)", """
        Runs any command — menu commands (`edit.split`), effects (`effect.normalize`), macros \
        (`macro.<uuid>`). Parameter names are matched to the command's parameters ignoring case, spaces \
        and punctuation; values are converted to the declared type (numbers, booleans, choice names).
        """, parameters: [P("commandID", "A command id (see Core commands, or `sonique.commands()`)."), P("params", "Object of named parameters (optional).")],
        returns: "The command's result (for example the id of a new label or track), or `null`.",
        example: "sonique.run(sonique.core.split);\nconst id = sonique.run(\"label.add\", { start: 1, end: 2, text: \"Chorus\" });"),
        Entry("sonique.commands()", "Every command available right now, with its parameters (id, name, type, default, choices, min, max, unit, help).",
              returns: "Array of `{ id, name, category, help, parameters: [...] }`.",
              example: "for (const c of sonique.commands()) if (c.category === \"EQ and Filters\") console.log(c.id, c.name);"),
        Entry("sonique.command(id)", "The description of one command, or `null` if it does not exist.", returns: "object or null",
              example: "console.log(sonique.command(\"effect.compressor\").parameters.map(p => p.id));"),
        Entry("sonique.project()", "A snapshot of the project: rate, tempo, duration, selection and tracks (see Project information).",
              returns: "object", example: "const p = sonique.project();\nconsole.log(p.rate, p.duration, p.tracks.length);"),
        Entry("sonique.core", "Constants for every core command id, e.g. `sonique.core.selectRange` is `\"select.range\"` (see Core commands).",
              returns: "object of strings", example: "sonique.run(sonique.core.trimAudio);"),
    ])

    static let selection = Section(id: "selection", title: "Selection", overview: "Effects and most edit commands act on the selection, like in the app.", entries: [
        Entry("sonique.select(start, end, trackIds?)", "Selects a time range, on the given tracks or on all tracks.", parameters: [
            P("start", "Start time in seconds."), P("end", "End time in seconds."),
            P("trackIds", "Optional array of track ids (from `sonique.project().tracks`)."),
        ], example: "const [voice] = sonique.tracks.list();\nsonique.select(10, 20, [voice.id]);"),
        Entry("sonique.selectAll()", "Selects everything on all tracks."),
        Entry("sonique.selectNone()", "Clears the selection."),
        Entry("select.range (relativeTo)", "For times relative to the end of the project or the current selection, run the command directly.",
              example: "// The last 5 seconds of the project:\nsonique.run(\"select.range\", { start: -5, end: 0, relativeTo: \"projectEnd\" });"),
    ])

    static let effects = Section(id: "effects", title: "Effects, generators and analyzers", overview: """
    Every effect, generator and analyzer is a command `effect.<id>` whose parameters are the ones shown in \
    its sheet. Effects process the selection; generators fill it (or insert their `duration` at the \
    cursor). Use `sonique.command("effect.<id>")` to list an effect's parameters, ranges and choices. \
    Omitted parameters keep their defaults.
    """, entries: [
        Entry("sonique.effect(effectID, params?)", "Applies an effect to the selection. `effectID` may omit the `effect.` prefix.", parameters: [
            P("effectID", "e.g. \"normalize\", \"highPass\", \"effect.reverb\"."), P("params", "Object of parameters (optional)."),
        ], returns: "The effect's result (analyzers return their report), or `null`.",
        example: "sonique.selectAll();\nsonique.effect(\"highPass\", { frequency: 80, rolloff: 24 });\nsonique.effect(\"normalize\", { peakLevel: -1 });"),
        Entry("Generators", "Select where the audio should go, then run the generator.",
              example: "const id = sonique.tracks.add(\"audio\", \"Tone\");\nsonique.select(0, 2, [id]);\nsonique.effect(\"tone\", { waveform: \"sine\", frequency: 1000, amplitude: 0.5 });"),
    ])

    static let labels = Section(id: "labels", title: "Labels", overview: "Labels live on label tracks; `labels.add` creates one if the project has none.", entries: [
        Entry("sonique.labels.add(start, end?, text?, trackId?)", "Adds a label. Omit `end` (or pass `start`) for a point label.", parameters: [
            P("start", "Seconds."), P("end", "Seconds (default: `start`)."), P("text", "Label text."), P("trackId", "Label track (default: the first label track)."),
        ], returns: "The new label's id.", example: "sonique.labels.add(12.5, 12.5, \"Verse 2\");"),
        Entry("sonique.labels.list()", "Every label on every label track, sorted by start time.",
              returns: "Array of `{ id, track, start, end, text }`.", example: "for (const l of sonique.labels.list()) console.log(l.start.toFixed(2), l.text);"),
        Entry("sonique.labels.remove(id)", "Removes a label."),
        Entry("sonique.labels.edit(id, changes)", "Changes a label's `text`, `start` and/or `end`.", example: "const [first] = sonique.labels.list();\nif (first) sonique.labels.edit(first.id, { text: \"Intro\" });"),
    ])

    static let tracks = Section(id: "tracks", title: "Tracks", overview: "Track objects are the ones in `sonique.project().tracks`.", entries: [
        Entry("sonique.tracks.list()", "All tracks, top to bottom.", returns: "Array of track objects."),
        Entry("sonique.tracks.get(id)", "One track, or `null`.", returns: "track object or null"),
        Entry("sonique.tracks.add(kind?, name?, channels?)", "Adds a track at the bottom.", parameters: [
            P("kind", "\"audio\" (default) or \"label\"."), P("name", "Track name."), P("channels", "1 (mono, default) or 2 (stereo)."),
        ], returns: "The new track's id.", example: "const id = sonique.tracks.add(\"audio\", \"Room tone\", 2);"),
        Entry("sonique.tracks.remove(id)", "Removes a track."),
        Entry("sonique.tracks.set(id, props)", "Changes `name`, `gain` (dB), `pan` (−1…1), `mute` and/or `solo`.",
              example: "for (const t of sonique.tracks.list()) if (t.kind === \"audio\") sonique.tracks.set(t.id, { gain: -3 });"),
    ])

    static let samples = Section(id: "samples", title: "Sample access", overview: """
    Scripts can read and replace audio directly for custom DSP. Samples are 32-bit floats (±1.0 full scale) \
    at the project rate. Transfers use `Float32Array`s backed by native memory (no per-sample conversion), \
    so moving a million samples takes a few milliseconds; process long tracks in blocks of a few seconds \
    to minutes. `samples.write` replaces audio (undoable) and extends the track if needed.
    """, entries: [
        Entry("sonique.samples.read(trackId, channel, start, frames)", "Reads samples. Gaps between clips read as silence.", parameters: [
            P("trackId", "Audio track id."), P("channel", "0 = left/mono, 1 = right."), P("start", "Start time in seconds."), P("frames", "Number of samples."),
        ], returns: "A `Float32Array` of exactly `frames` samples.",
        example: "const t = sonique.tracks.list().find(t => t.kind === \"audio\");\nconst x = sonique.samples.read(t.id, 0, 0, 48000);\nlet peak = 0;\nfor (const v of x) peak = Math.max(peak, Math.abs(v));\nconsole.log(\"peak\", 20 * Math.log10(peak), \"dBFS\");"),
        Entry("sonique.samples.write(trackId, channel, start, data)", "Replaces samples starting at `start`.", parameters: [
            P("data", "A `Float32Array` (subarrays are fine) or an array of numbers."),
        ], example: "const t = sonique.tracks.list().find(t => t.kind === \"audio\");\nconst x = sonique.samples.read(t.id, 0, 0, 48000);\nfor (let i = 0; i < x.length; i++) x[i] *= 0.5;   // −6 dB\nsonique.samples.write(t.id, 0, 0, x);"),
        Entry("sonique.samples.rate()", "The project sample rate in Hz.", returns: "number"),
    ])

    static let files = Section(id: "files", title: "Files", overview: """
    Sonique is sandboxed: scripts can read and write only where you have given it access — files you \
    opened, folders chosen with `sonique.chooseFolder()` / `sonique.chooseFile()`, and the app's own folders.
    """, entries: [
        Entry("sonique.open(path)", "Opens an audio file or project as the current project.", parameters: [P("path", "Absolute path; `~` is expanded.")]),
        Entry("sonique.export(path, format?, options?)", "Exports the project (or the selection with `range: \"selection\"`).", parameters: [
            P("path", "Destination file; the extension is added if missing."), P("format", "wav, aiff, caf, flac, alac, m4a, mp3, ogg or opus (default: from the path)."),
            P("options", "Export options (see the table below)."),
        ], returns: "The path written.",
        example: "const folder = sonique.chooseFolder(\"Where should the file go?\");\nif (folder) sonique.export(folder + \"/mix.mp3\", \"mp3\", { bitRate: 256, metadata: { title: \"Mix\" } });"),
        Entry("sonique.chooseFolder(prompt?)", "Shows a folder panel and grants access to the chosen folder.", returns: "The folder path, or `null` if cancelled."),
        Entry("sonique.chooseFile(prompt?, types?)", "Shows an open panel.", parameters: [P("types", "Array of allowed extensions (default: audio files).")],
              returns: "The file path, or `null` if cancelled."),
    ], tables: [Table(headers: ["Export option", "Meaning"], rows: ExportOptionKey.all.map { ["`\($0.key)`", $0.help] })])

    static let console = Section(id: "console", title: "Console and utilities", entries: [
        Entry("console.log(...values)", "Prints to the console transcript. Objects and typed arrays are formatted readably. `console.info`, `console.warn`, `console.error` and `console.debug` print with their own style; `print` is an alias of `console.log`.",
              example: "console.log(\"tracks:\", sonique.tracks.list().map(t => t.name));\nconsole.warn(\"careful\");"),
        Entry("console.assert(condition, ...values)", "Prints an error when `condition` is false."),
        Entry("console.time(label?) / console.timeEnd(label?)", "Measures elapsed time.", example: "console.time(\"scan\");\nsonique.project();\nconsole.timeEnd(\"scan\");"),
        Entry("sonique.sleep(ms)", "Pauses the script for `ms` milliseconds (also available as the global `sleep(ms)`). Stop interrupts it.", example: "sonique.run(sonique.core.play);\nsleep(2000);\nsonique.run(sonique.core.stop);"),
    ])
}

extension ScriptReference.Section {
    init(id: String, title: String, entries: [ScriptReference.Entry]) {
        self.init(id: id, title: title, overview: "", entries: entries)
    }
}
