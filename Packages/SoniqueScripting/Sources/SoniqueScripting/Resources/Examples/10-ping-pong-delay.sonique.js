// @name Make a stereo ping-pong delay with the samples API
// @description A DSP script: echoes bounce between left and right on the selected stereo track (or the first stereo track), written in plain JavaScript on Float32Arrays.

const DELAY_SECONDS = 0.3;
const FEEDBACK = 0.5;       // 0…0.95
const MIX = 0.4;            // echo level added to the dry signal
const BLOCK = 1 << 16;

const project = sonique.project();
const selected = project.selection.tracks;
const track = project.tracks.find(t => t.kind === "audio" && t.channels === 2 && (selected.length === 0 || selected.includes(t.id)))
    || project.tracks.find(t => t.kind === "audio" && t.channels === 2);
if (!track) throw new Error("Select a stereo track first.");

const rate = project.rate;
const hasRange = project.selection.end > project.selection.start;
const start = hasRange ? project.selection.start : 0;
const end = hasRange ? project.selection.end : track.clips.reduce((m, c) => Math.max(m, c.end), 0);
const total = Math.round((end - start) * rate);

// Circular delay lines, one per side. The left line is fed by the input; each line feeds the other.
const d = Math.max(1, Math.round(DELAY_SECONDS * rate));
const lineL = new Float32Array(d);
const lineR = new Float32Array(d);
let p = 0;

for (let pos = 0; pos < total; pos += BLOCK) {
    const n = Math.min(BLOCK, total - pos);
    const t = start + pos / rate;
    const left = sonique.samples.read(track.id, 0, t, n);
    const right = sonique.samples.read(track.id, 1, t, n);
    for (let i = 0; i < n; i++) {
        const echoL = lineL[p];
        const echoR = lineR[p];
        const input = 0.5 * (left[i] + right[i]);
        lineL[p] = input + FEEDBACK * echoR;   // bounce right → left
        lineR[p] = FEEDBACK * echoL;           // bounce left → right
        left[i] += MIX * echoL;
        right[i] += MIX * echoR;
        p = p + 1 === d ? 0 : p + 1;
    }
    sonique.samples.write(track.id, 0, t, left);
    sonique.samples.write(track.id, 1, t, right);
}

console.log(`Ping-pong delay (${DELAY_SECONDS * 1000} ms, feedback ${FEEDBACK}) applied to “${track.name}”.`);
