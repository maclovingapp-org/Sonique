<!-- Generated from ScriptReference.standard (Packages/SoniqueScripting). Do not edit by hand: -->
<!-- run `SONIQUE_WRITE_DOCS=1 swift test --filter ReferenceTests` in Packages/SoniqueScripting. -->

# Sonique Script Reference

Sonique Script is JavaScript (JavaScriptCore, modern ECMAScript) with a `sonique` object that drives everything Sonique can do: selections, every effect, generator and analyzer, labels, tracks, export, and direct sample access through `Float32Array`s. It replaces Audacity's Nyquist Prompt and mod-script-pipe. Open **Scripting ▸ Console** to try lines interactively, or **Scripting ▸ Run Script…** to run a `.sonique.js` file. Everything a script does is undoable, one step per command.

## Contents

- [Getting started](#getting-started)
- [Execution, stopping and errors](#execution)
- [The sonique object](#sonique)
- [Selection](#selection)
- [Effects, generators and analyzers](#effects)
- [Labels](#labels)
- [Tracks](#tracks)
- [Sample access](#samples)
- [Files](#files)
- [Console and utilities](#console)
- [Project information](#project)
- [Core commands](#core-commands)
- [Common effect commands](#effect-commands)
- [Macros](#macros)
- [Importing Audacity macros](#audacity-macros)
- [Errors](#errors)
- [Example scripts](#examples)

<a id="getting-started"></a>

## Getting started

A script is a plain JavaScript program. The `sonique` object is always available; every call is synchronous (no `await` needed) and returns when Sonique has finished the operation. The value of the last statement is shown when the script finishes.

```js
// Fade in the first two seconds of every audio track, then report.
const project = sonique.project();
sonique.select(0, Math.min(2, project.duration));
sonique.effect("fadeIn");
console.log(`Faded ${project.tracks.filter(t => t.kind === "audio").length} track(s).`);
```

Save scripts with the `.sonique.js` extension. **Scripting ▸ Examples** opens the bundled examples (listed at the end of this reference); they are a good starting point for your own.

<a id="execution"></a>

## Execution, stopping and errors

- **Threading.** Scripts run on their own thread with their own JavaScript virtual machine, so Sonique stays responsive. Each `sonique` call is carried out on the main thread, in order, exactly like the equivalent menu command, and is undoable.
- **Stop.** The console's Stop button ends a script at once — even a tight `while (true) {}` loop — and also cancels the operation it is waiting for. Settings ▸ Scripting can stop scripts automatically after a time limit.
- **Fresh globals.** Each run of a script starts with fresh globals. Lines typed in the console share one context until **Reset Console**.
- **Errors.** An uncaught exception stops the script and is reported with its line number. Errors from commands (for example an unknown effect id or an invalid parameter) are thrown as JavaScript `Error`s you can catch with `try … catch`.
- **Environment.** Standard ECMAScript built-ins (`Math`, `JSON`, `Map`, typed arrays, `Date`…) are available. There is no DOM, no network access, no `setTimeout` (use `sleep`) and no file-system API: use `sonique.open` / `sonique.export` and the file panels (`sonique.chooseFolder`).

<a id="sonique"></a>

## The sonique object

Commands, project information and constants.

### `sonique.version`

Version of the scripting API (currently "1.0").

**Returns** string

### `sonique.appVersion`

Sonique's version string.

**Returns** string

### `sonique.run(commandID, params?)`

Runs any command — menu commands (`edit.split`), effects (`effect.normalize`), macros (`macro.<uuid>`). Parameter names are matched to the command's parameters ignoring case, spaces and punctuation; values are converted to the declared type (numbers, booleans, choice names).

**Parameters**

- `commandID`: A command id (see Core commands, or `sonique.commands()`).
- `params`: Object of named parameters (optional).

**Returns** The command's result (for example the id of a new label or track), or `null`.

```js
sonique.run(sonique.core.split);
const id = sonique.run("label.add", { start: 1, end: 2, text: "Chorus" });
```

### `sonique.commands()`

Every command available right now, with its parameters (id, name, type, default, choices, min, max, unit, help).

**Returns** Array of `{ id, name, category, help, parameters: [...] }`.

```js
for (const c of sonique.commands()) if (c.category === "EQ and Filters") console.log(c.id, c.name);
```

### `sonique.command(id)`

The description of one command, or `null` if it does not exist.

**Returns** object or null

```js
console.log(sonique.command("effect.compressor").parameters.map(p => p.id));
```

### `sonique.project()`

A snapshot of the project: rate, tempo, duration, selection and tracks (see Project information).

**Returns** object

```js
const p = sonique.project();
console.log(p.rate, p.duration, p.tracks.length);
```

### `sonique.core`

Constants for every core command id, e.g. `sonique.core.selectRange` is `"select.range"` (see Core commands).

**Returns** object of strings

```js
sonique.run(sonique.core.trimAudio);
```

<a id="selection"></a>

## Selection

Effects and most edit commands act on the selection, like in the app.

### `sonique.select(start, end, trackIds?)`

Selects a time range, on the given tracks or on all tracks.

**Parameters**

- `start`: Start time in seconds.
- `end`: End time in seconds.
- `trackIds`: Optional array of track ids (from `sonique.project().tracks`).

```js
const [voice] = sonique.tracks.list();
sonique.select(10, 20, [voice.id]);
```

### `sonique.selectAll()`

Selects everything on all tracks.

### `sonique.selectNone()`

Clears the selection.

### `select.range (relativeTo)`

For times relative to the end of the project or the current selection, run the command directly.

```js
// The last 5 seconds of the project:
sonique.run("select.range", { start: -5, end: 0, relativeTo: "projectEnd" });
```

<a id="effects"></a>

## Effects, generators and analyzers

Every effect, generator and analyzer is a command `effect.<id>` whose parameters are the ones shown in its sheet. Effects process the selection; generators fill it (or insert their `duration` at the cursor). Use `sonique.command("effect.<id>")` to list an effect's parameters, ranges and choices. Omitted parameters keep their defaults.

### `sonique.effect(effectID, params?)`

Applies an effect to the selection. `effectID` may omit the `effect.` prefix.

**Parameters**

- `effectID`: e.g. "normalize", "highPass", "effect.reverb".
- `params`: Object of parameters (optional).

**Returns** The effect's result (analyzers return their report), or `null`.

```js
sonique.selectAll();
sonique.effect("highPass", { frequency: 80, rolloff: 24 });
sonique.effect("normalize", { peakLevel: -1 });
```

### `Generators`

Select where the audio should go, then run the generator.

```js
const id = sonique.tracks.add("audio", "Tone");
sonique.select(0, 2, [id]);
sonique.effect("tone", { waveform: "sine", frequency: 1000, amplitude: 0.5 });
```

<a id="labels"></a>

## Labels

Labels live on label tracks; `labels.add` creates one if the project has none.

### `sonique.labels.add(start, end?, text?, trackId?)`

Adds a label. Omit `end` (or pass `start`) for a point label.

**Parameters**

- `start`: Seconds.
- `end`: Seconds (default: `start`).
- `text`: Label text.
- `trackId`: Label track (default: the first label track).

**Returns** The new label's id.

```js
sonique.labels.add(12.5, 12.5, "Verse 2");
```

### `sonique.labels.list()`

Every label on every label track, sorted by start time.

**Returns** Array of `{ id, track, start, end, text }`.

```js
for (const l of sonique.labels.list()) console.log(l.start.toFixed(2), l.text);
```

### `sonique.labels.remove(id)`

Removes a label.

### `sonique.labels.edit(id, changes)`

Changes a label's `text`, `start` and/or `end`.

```js
const [first] = sonique.labels.list();
if (first) sonique.labels.edit(first.id, { text: "Intro" });
```

<a id="tracks"></a>

## Tracks

Track objects are the ones in `sonique.project().tracks`.

### `sonique.tracks.list()`

All tracks, top to bottom.

**Returns** Array of track objects.

### `sonique.tracks.get(id)`

One track, or `null`.

**Returns** track object or null

### `sonique.tracks.add(kind?, name?, channels?)`

Adds a track at the bottom.

**Parameters**

- `kind`: "audio" (default) or "label".
- `name`: Track name.
- `channels`: 1 (mono, default) or 2 (stereo).

**Returns** The new track's id.

```js
const id = sonique.tracks.add("audio", "Room tone", 2);
```

### `sonique.tracks.remove(id)`

Removes a track.

### `sonique.tracks.set(id, props)`

Changes `name`, `gain` (dB), `pan` (−1…1), `mute` and/or `solo`.

```js
for (const t of sonique.tracks.list()) if (t.kind === "audio") sonique.tracks.set(t.id, { gain: -3 });
```

<a id="samples"></a>

## Sample access

Scripts can read and replace audio directly for custom DSP. Samples are 32-bit floats (±1.0 full scale) at the project rate. Transfers use `Float32Array`s backed by native memory (no per-sample conversion), so moving a million samples takes a few milliseconds; process long tracks in blocks of a few seconds to minutes. `samples.write` replaces audio (undoable) and extends the track if needed.

### `sonique.samples.read(trackId, channel, start, frames)`

Reads samples. Gaps between clips read as silence.

**Parameters**

- `trackId`: Audio track id.
- `channel`: 0 = left/mono, 1 = right.
- `start`: Start time in seconds.
- `frames`: Number of samples.

**Returns** A `Float32Array` of exactly `frames` samples.

```js
const t = sonique.tracks.list().find(t => t.kind === "audio");
const x = sonique.samples.read(t.id, 0, 0, 48000);
let peak = 0;
for (const v of x) peak = Math.max(peak, Math.abs(v));
console.log("peak", 20 * Math.log10(peak), "dBFS");
```

### `sonique.samples.write(trackId, channel, start, data)`

Replaces samples starting at `start`.

**Parameters**

- `data`: A `Float32Array` (subarrays are fine) or an array of numbers.

```js
const t = sonique.tracks.list().find(t => t.kind === "audio");
const x = sonique.samples.read(t.id, 0, 0, 48000);
for (let i = 0; i < x.length; i++) x[i] *= 0.5;   // −6 dB
sonique.samples.write(t.id, 0, 0, x);
```

### `sonique.samples.rate()`

The project sample rate in Hz.

**Returns** number

<a id="files"></a>

## Files

Sonique is sandboxed: scripts can read and write only where you have given it access — files you opened, folders chosen with `sonique.chooseFolder()` / `sonique.chooseFile()`, and the app's own folders.

### `sonique.open(path)`

Opens an audio file or project as the current project.

**Parameters**

- `path`: Absolute path; `~` is expanded.

### `sonique.export(path, format?, options?)`

Exports the project (or the selection with `range: "selection"`).

**Parameters**

- `path`: Destination file; the extension is added if missing.
- `format`: wav, aiff, caf, flac, alac, m4a, mp3, ogg or opus (default: from the path).
- `options`: Export options (see the table below).

**Returns** The path written.

```js
const folder = sonique.chooseFolder("Where should the file go?");
if (folder) sonique.export(folder + "/mix.mp3", "mp3", { bitRate: 256, metadata: { title: "Mix" } });
```

### `sonique.chooseFolder(prompt?)`

Shows a folder panel and grants access to the chosen folder.

**Returns** The folder path, or `null` if cancelled.

### `sonique.chooseFile(prompt?, types?)`

Shows an open panel.

**Parameters**

- `types`: Array of allowed extensions (default: audio files).

**Returns** The file path, or `null` if cancelled.

| Export option | Meaning |
| --- | --- |
| `range` | "project" (default), "selection" or "tracks". |
| `tracks` | Track ids to export when range is "tracks". |
| `sampleRate` | Output sample rate in Hz (default: project rate). |
| `channels` | Output channel count, 1 or 2 (default: automatic). |
| `bitDepth` | PCM bit depth: 16, 24 or 32 (32 = float for WAV/CAF). |
| `bitRate` | Lossy bit rate in kbps (MP3, AAC, Opus). |
| `quality` | Lossy quality 0–10 (Vorbis, VBR MP3/AAC). |
| `bitRateMode` | "cbr", "abr" or "vbr" (MP3/AAC). |
| `includeMasterEffects` | Render master effects (default true). |
| `normalize` | Normalize on export (default false). |
| `metadata` | Object with title, artist, album, trackNumber, year, genre, comments… |
| `overwrite` | Replace an existing file (default false: a unique name is chosen). |

<a id="console"></a>

## Console and utilities


### `console.log(...values)`

Prints to the console transcript. Objects and typed arrays are formatted readably. `console.info`, `console.warn`, `console.error` and `console.debug` print with their own style; `print` is an alias of `console.log`.

```js
console.log("tracks:", sonique.tracks.list().map(t => t.name));
console.warn("careful");
```

### `console.assert(condition, ...values)`

Prints an error when `condition` is false.

### `console.time(label?) / console.timeEnd(label?)`

Measures elapsed time.

```js
console.time("scan");
sonique.project();
console.timeEnd("scan");
```

### `sonique.sleep(ms)`

Pauses the script for `ms` milliseconds (also available as the global `sleep(ms)`). Stop interrupts it.

```js
sonique.run(sonique.core.play);
sleep(2000);
sonique.run(sonique.core.stop);
```

<a id="project"></a>

## Project information

`sonique.project()` returns a snapshot; call it again after commands that change the project. All times are in seconds.

| Field | Type | Meaning |
| --- | --- | --- |
| `name` | string | Project name. |
| `rate` | number | Project sample rate (Hz). |
| `tempo` | number | Project tempo (BPM). |
| `duration` | number | End of the last clip or label. |
| `selection` | object | `{ start, end, tracks: [trackId] }`. |
| `tracks` | array | Track objects, top to bottom. |
| `tracks[i].id` | string | Stable id used by every API taking a track. |
| `tracks[i].name` | string | Track name. |
| `tracks[i].kind` | string | "audio", "label" or "time". |
| `tracks[i].channels` | number | 1 or 2 for audio tracks, 0 otherwise. |
| `tracks[i].gain` / `pan` | number | Gain in dB, pan −1…1. |
| `tracks[i].mute` / `solo` | boolean | Mute and solo state. |
| `tracks[i].clips` | array | `{ id, name, start, end }` for each clip (audio tracks). |
| `tracks[i].labels` | array | `{ id, start, end, text }` for each label (label tracks). |

<a id="core-commands"></a>

## Core commands

These commands are always available. Run them with `sonique.run(id, params)` or through the constants in `sonique.core` (key column). Every menu command, effect and macro is also a command — `sonique.commands()` lists them all.

| Command id | `sonique.core` key | Parameters | Description |
| --- | --- | --- | --- |
| `select.all` | `selectAll` | — | Selects all audio on all tracks. |
| `select.none` | `selectNone` | — | Clears the selection. |
| `select.range` | `selectRange` | `start` = 0 s, `end` = 0 s, `relativeTo` = "projectStart", `tracks` | Selects a time range, optionally restricted to tracks. |
| `select.tracks` | `selectTracks` | `tracks`, `trackIndex`, `trackCount` = 1, `mode` = "set" | Changes which tracks are selected. |
| `select.clip` | `selectClip` | `track`, `clip` | Selects a clip's time range on its track. |
| `select.cursor` | `setCursor` | `time` = 0 s | Places the edit cursor (empty selection). |
| `edit.undo` | `undo` | — | Undoes the last change. |
| `edit.redo` | `redo` | — | Redoes the last undone change. |
| `edit.cut` | `cut` | — | Cuts the selection to the clipboard (ripples later audio). |
| `edit.copy` | `copy` | — | Copies the selection to the clipboard. |
| `edit.paste` | `paste` | — | Pastes the clipboard at the cursor. |
| `edit.delete` | `delete` | — | Deletes the selection (ripples later audio). |
| `edit.duplicate` | `duplicate` | — | Copies the selection into a new track. |
| `edit.splitCut` | `splitCut` | — | Cuts the selection leaving a gap. |
| `edit.splitDelete` | `splitDelete` | — | Deletes the selection leaving a gap. |
| `edit.silenceAudio` | `silenceAudio` | — | Replaces the selection with silence. |
| `edit.trimAudio` | `trimAudio` | — | Removes everything outside the selection on the selected tracks. |
| `edit.split` | `split` | — | Splits clips at the selection boundaries. |
| `edit.splitNew` | `splitNew` | — | Moves the selection into a new track. |
| `edit.join` | `join` | — | Joins the clips in the selection. |
| `edit.detachAtSilences` | `detachAtSilences` | — | Splits clips wherever the selection contains silence. |
| `label.add` | `addLabel` | `start` s, `end` s, `text` = "", `track` | Adds a label; returns the new label id. |
| `label.remove` | `removeLabel` | `label` | Removes a label. |
| `label.edit` | `editLabel` | `label`, `text`, `start` s, `end` s | Changes a label's text or times. |
| `track.add` | `addTrack` | `kind` = "audio", `name`, `channels` = 1 | Adds a track; returns the new track id. |
| `track.remove` | `removeTrack` | `track` | Removes a track. |
| `track.set` | `setTrack` | `track`, `name`, `gain` dB, `pan`, `mute`, `solo` | Changes track properties; omitted ones are unchanged. |
| `track.mixAndRender` | `mixAndRender` | `tracks` | Mixes the selected tracks into one new track. |
| `track.stereoToMono` | `stereoToMono` | `tracks` | Mixes the selected stereo tracks down to mono. |
| `project.setRate` | `setProjectRate` | `rate` = 48000 Hz | Changes the project sample rate. |
| `project.setTempo` | `setTempo` | `bpm` = 120 BPM | Changes the project tempo. |
| `file.new` | `newProject` | — | Creates a new empty project and makes it current. |
| `file.open` | `openProject` | `path` | Opens a project or audio file as the current project. |
| `file.import` | `importAudio` | `path`, `start` s | Imports an audio file into new tracks. |
| `file.save` | `save` | — | Saves the current project. |
| `file.export` | `exportAudio` | `path`, `format` = "wav", `range`, `tracks`, `sampleRate`, `channels`, `bitDepth`, `bitRate`, `quality`, `bitRateMode`, `includeMasterEffects`, `normalize`, `metadata`, `overwrite` | Exports the project; see the export option keys for the remaining parameters. |
| `file.exportMultiple` | `exportMultiple` | `folder`, `format` = "wav", `splitBy` = "labels", `nameTemplate` = "{n} {label}" | Exports one file per label region or per track. |
| `file.exportLabels` | `exportLabels` | `path` | Writes labels as an Audacity-compatible .txt file. |
| `file.chooseFolder` | `chooseFolder` | `prompt` | Asks the user for a folder and grants access; returns its path or null. |
| `file.chooseFile` | `chooseFile` | `prompt`, `types` | Asks the user for a file and grants access; returns its path or null. |
| `transport.play` | `play` | — | Starts playback of the selection (or from the cursor). |
| `transport.stop` | `stop` | — | Stops playback or recording. |
| `transport.seek` | `seek` | `time` = 0 s | Moves the playhead. |
| `analyze.loudness` | `measureLoudness` | `tracks` | EBU R128 measurement of the selection (or whole tracks). Returns { integrated, momentaryMax, shortTermMax, range, truePeak, peak, rms }. |

<a id="effect-commands"></a>

## Common effect commands

The effects below are the ones used by the built-in macros and the examples. Every other effect in the Effect, Generate and Analyze menus is available the same way as `effect.<id>`; its parameters are listed by `sonique.command(id)`.

| Command id | `sonique.core` key | Parameters | Description |
| --- | --- | --- | --- |
| `effect.amplify` | `amplify` | `gain` = 0 dB, `allowClipping` = false | Changes the volume of the selection. |
| `effect.normalize` | `normalize` | `peakLevel` = -1 dB, `applyGain` = true, `removeDCOffset` = true, `stereoIndependent` = false | Scales the selection so its peak hits a target. |
| `effect.loudnessNormalization` | `loudnessNormalization` | `target` = -23 LUFS, `mode` = "lufs", `truePeakCeiling` = -1 dBTP, `stereoIndependent` = false, `dualMono` = true | Normalizes perceived loudness (EBU R128) or RMS. |
| `effect.compressor` | `compressor` | `threshold` = -12 dB, `ratio` = 4 :1, `attack` = 10 ms, `release` = 100 ms, `knee` = 6 dB, `makeupGain` = 0 dB, `lookahead` = 0 ms | Reduces dynamic range. |
| `effect.limiter` | `limiter` | `ceiling` = -1 dB, `inputGain` = 0 dB, `release` = 50 ms, `lookahead` = 5 ms, `truePeak` = true | Prevents peaks from exceeding a ceiling. |
| `effect.fadeIn` | `fadeIn` | — | Linear fade from silence across the selection. |
| `effect.fadeOut` | `fadeOut` | — | Linear fade to silence across the selection. |
| `effect.highPass` | `highPass` | `frequency` = 80 Hz, `rolloff` = 12 dB/oct | Attenuates frequencies below the cutoff. |
| `effect.lowPass` | `lowPass` | `frequency` = 8000 Hz, `rolloff` = 12 dB/oct | Attenuates frequencies above the cutoff. |
| `effect.notch` | `notch` | `frequency` = 60 Hz, `q` = 1 | Removes a narrow band. |
| `effect.bassTreble` | `bassTreble` | `bass` = 0 dB, `treble` = 0 dB, `gain` = 0 dB | Shelving tone controls. |
| `effect.graphicEQ` | `graphicEQ` | — | Fixed-band equalizer. |
| `effect.filterCurveEQ` | `filterCurveEQ` | `curve` | Drawn-curve equalizer. |
| `effect.noiseReduction` | `noiseReduction` | `reduction` = 12 dB, `sensitivity` = 6, `smoothing` = 3 | Spectral noise reduction using the captured noise profile. |
| `effect.noiseSuppression` | `noiseSuppression` | `amount` = 12 dB | Speech denoiser (spectral subtraction + Wiener filter). |
| `effect.noiseGate` | `noiseGate` | `threshold` = -40 dB | Attenuates audio below a threshold. |
| `effect.clickRemoval` | `clickRemoval` | `threshold` = 200, `width` = 20 smp | Removes clicks and pops. |
| `effect.clipFix` | `clipFix` | `threshold` = 95 %, `gain` = -9 dB | Reconstructs clipped peaks. |
| `effect.repair` | `repair` | — | Interpolates a short (≤ 128 samples) damaged selection. |
| `effect.truncateSilence` | `truncateSilence` | `threshold` = -40 dB, `minimum` = 0.5 s, `action` = "truncate", `truncateTo` = 0.5 s, `compress` = 50 %, `independent` = false | Shortens or compresses silent passages. |
| `effect.echo` | `echo` | `delay` = 1 s, `decay` = 0.5 | Repeating echo. |
| `effect.reverb` | `reverb` | `roomSize` = 75 %, `preDelay` = 10 ms, `reverberance` = 50 %, `damping` = 50 %, `wetGain` = -1 dB, `dryGain` = -1 dB, `stereoWidth` = 100 %, `wetOnly` = false | Algorithmic room reverb. |
| `effect.changePitch` | `changePitch` | `semitones` = 0 st | Changes pitch without changing tempo. |
| `effect.changeTempo` | `changeTempo` | `percent` = 0 % | Changes tempo without changing pitch. |
| `effect.changeSpeed` | `changeSpeed` | `percent` = 0 % | Resamples, changing both speed and pitch. |
| `effect.paulstretch` | `paulstretch` | `stretchFactor` = 10, `timeResolution` = 0.25 s | Extreme time stretch. |
| `effect.phaser` | `phaser` | — | Sweeping phase cancellation. |
| `effect.wahwah` | `wahwah` | — | Sweeping band-pass filter. |
| `effect.tremolo` | `tremolo` | — | Periodic amplitude modulation. |
| `effect.distortion` | `distortion` | — | Waveshaping distortion. |
| `effect.reverse` | `reverse` | — | Reverses the selection. |
| `effect.invert` | `invert` | — | Flips the polarity of the selection. |
| `effect.repeat` | `repeatAudio` | `count` = 1 | Repeats the selection. |
| `effect.tone` | `tone` | `waveform` = "sine", `frequency` = 440 Hz, `amplitude` = 0.8, `duration` = 30 s | Generates a periodic tone. |
| `effect.noise` | `noise` | `type` = "white", `amplitude` = 0.8, `duration` = 30 s | Generates noise. |
| `effect.chirp` | `chirp` | `startFrequency` = 440 Hz, `endFrequency` = 1320 Hz, `duration` = 30 s | Generates a frequency sweep. |
| `effect.dtmf` | `dtmf` | `sequence` = "audacity", `dutyCycle` = 55 %, `amplitude` = 0.8 | Generates telephone dial tones. |
| `effect.silence` | `silence` | `duration` = 30 s | Generates silence. |

<a id="macros"></a>

## Macros

Macros (Tools ▸ Macro Manager) are lists of commands with parameters — the same commands scripts use. They can be applied to the current project, to a batch of files (**Apply to Files…**: each file is opened, processed and exported to an output folder), run from the Command palette, or given a keyboard shortcut. Built-in macros: **Fade Ends** (fade in the first and out the last second) and **MP3 Conversion** (normalize to −1 dB, export MP3). Each macro is stored as JSON in `~/Library/Application Support/Sonique/Macros` and can be exported and shared:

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

When a macro is applied to files, its export steps write into the output folder; if it has none, each file is exported in the chosen format. Output names use the template tokens `{name}` (input name), `{macro}`, `{index}` and `{format}`. Saved macros are commands too: `sonique.run("macro.<uuid>")`.

<a id="audacity-macros"></a>

## Importing Audacity macros

Macro Manager ▸ Import accepts Audacity macro `.txt` files. Known commands and parameters are translated (for example Amplify's linear `Ratio` becomes `gain` in dB and Change Pitch's `Percentage` becomes `semitones`). Parameters without an equivalent are listed in the step's note; unknown commands — including Nyquist Prompt — are imported as disabled steps with an explanation, so nothing is lost. The translation table:

| Audacity command | Sonique command |
| --- | --- |
| `Select` | `select.range` |
| `SelectTime` | `select.range` |
| `SelectTracks` | `select.tracks` |
| `SelectAll` | `select.all` |
| `SelectNone` | `select.none` |
| `Undo` | `edit.undo` |
| `Redo` | `edit.redo` |
| `Cut` | `edit.cut` |
| `Copy` | `edit.copy` |
| `Paste` | `edit.paste` |
| `Delete` | `edit.delete` |
| `Duplicate` | `edit.duplicate` |
| `SplitCut` | `edit.splitCut` |
| `SplitDelete` | `edit.splitDelete` |
| `Trim` | `edit.trimAudio` |
| `Split` | `edit.split` |
| `SplitNew` | `edit.splitNew` |
| `Join` | `edit.join` |
| `Disjoin` | `edit.detachAtSilences` |
| `Silence` | `edit.silenceAudio` |
| `AddLabel` | `label.add` |
| `NewMonoTrack` | `track.add` |
| `NewStereoTrack` | `track.add` |
| `NewLabelTrack` | `track.add` |
| `MixAndRender` | `track.mixAndRender` |
| `StereoToMono` | `track.stereoToMono` |
| `Export2` | `file.export` |
| `ExportMp3` | `file.export` |
| `ExportWav` | `file.export` |
| `ExportOgg` | `file.export` |
| `ExportFLAC` | `file.export` |
| `ExportAiff` | `file.export` |
| `ExportOpus` | `file.export` |
| `ExportMultiple` | `file.exportMultiple` |
| `ExportLabels` | `file.exportLabels` |
| `Import2` | `file.import` |
| `SaveProject2` | `file.save` |
| `Save` | `file.save` |
| `Play` | `transport.play` |
| `PlayStop` | `transport.play` |
| `Stop` | `transport.stop` |
| `Amplify` | `effect.amplify` |
| `Normalize` | `effect.normalize` |
| `LoudnessNormalization` | `effect.loudnessNormalization` |
| `Compressor` | `effect.compressor` |
| `LegacyCompressor` | `effect.compressor` |
| `Limiter` | `effect.limiter` |
| `LegacyLimiter` | `effect.limiter` |
| `FadeIn` | `effect.fadeIn` |
| `FadeOut` | `effect.fadeOut` |
| `HighPassFilter` | `effect.highPass` |
| `High-passFilter` | `effect.highPass` |
| `LowPassFilter` | `effect.lowPass` |
| `Low-passFilter` | `effect.lowPass` |
| `NotchFilter` | `effect.notch` |
| `BassAndTreble` | `effect.bassTreble` |
| `BassTreble` | `effect.bassTreble` |
| `FilterCurve` | `effect.filterCurveEQ` |
| `GraphicEq` | `effect.filterCurveEQ` |
| `Equalization` | `effect.filterCurveEQ` |
| `NoiseReduction` | `effect.noiseReduction` |
| `NoiseGate` | `effect.noiseGate` |
| `ClickRemoval` | `effect.clickRemoval` |
| `ClipFix` | `effect.clipFix` |
| `Repair` | `effect.repair` |
| `TruncateSilence` | `effect.truncateSilence` |
| `Echo` | `effect.echo` |
| `Reverb` | `effect.reverb` |
| `ChangePitch` | `effect.changePitch` |
| `ChangeTempo` | `effect.changeTempo` |
| `ChangeSpeed` | `effect.changeSpeed` |
| `Paulstretch` | `effect.paulstretch` |
| `Phaser` | `effect.phaser` |
| `Wahwah` | `effect.wahwah` |
| `Tremolo` | `effect.tremolo` |
| `Distortion` | `effect.distortion` |
| `Reverse` | `effect.reverse` |
| `Invert` | `effect.invert` |
| `Repeat` | `effect.repeat` |
| `Tone` | `effect.tone` |
| `Chirp` | `effect.chirp` |
| `Noise` | `effect.noise` |
| `DtmfTones` | `effect.dtmf` |
| `DTMFTones` | `effect.dtmf` |

<a id="errors"></a>

## Errors

Script failures are reported with a kind:

| Kind | When |
| --- | --- |
| syntax | The script does not parse; nothing ran. The line and column are shown. |
| exception | An uncaught JavaScript exception, including command errors (unknown command, invalid parameter, missing track). |
| cancelled | Stop was pressed. |
| timeLimitExceeded | The script ran longer than the limit in Settings ▸ Scripting. |
| busy | Another script is still running. |

<a id="examples"></a>

## Example scripts

Open them from Scripting ▸ Examples; each is a complete, commented script.

| Example | What it does |
| --- | --- |
| **Normalize each clip separately** (`01-normalize-each-clip.sonique.js`) | Normalizes every clip on every audio track to its own −1 dB peak, one clip at a time. |
| **Split by labels and export chapters** (`02-export-chapters.sonique.js`) | Exports one file per chapter, using region labels (or point labels as chapter starts) for names and boundaries. |
| **Batch podcast cleanup** (`03-podcast-cleanup.sonique.js`) | High-pass 80 Hz, noise suppression, compression, loudness to −16 LUFS and a −1 dBTP limiter — on this project or on a batch of files. |
| **Generate a test tone sequence** (`04-test-tone-sequence.sonique.js`) | Creates a new track with one-second sine tones at octave frequencies from 63 Hz to 16 kHz, separated by silence and labelled. |
| **Label every N seconds** (`05-label-every-n-seconds.sonique.js`) | Adds a point label every N seconds across the project (like Regular Interval Labels), numbered and time-stamped. |
| **Fade all clip edges** (`06-fade-clip-edges.sonique.js`) | Applies a short fade-in and fade-out to both ends of every clip, removing clicks at edit points. |
| **Swap stereo channels via samples API** (`07-swap-stereo-channels.sonique.js`) | Exchanges the left and right channels of every stereo track, block by block, with the Float32Array sample API. |
| **Report loudness of every track** (`08-report-loudness.sonique.js`) | Prints integrated loudness (LUFS), loudness range, true peak, and sample peak / RMS for each audio track. |
| **Remove silences over 2 s** (`09-remove-long-silences.sonique.js`) | Finds passages where every audio track stays below −50 dBFS for more than 2 s and deletes them, keeping 0.25 s of room tone at each edge. |
| **Make a stereo ping-pong delay with the samples API** (`10-ping-pong-delay.sonique.js`) | A DSP script: echoes bounce between left and right on the selected stereo track (or the first stereo track), written in plain JavaScript on Float32Arrays. |
