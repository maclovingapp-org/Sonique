// @name Remove silences over 2 s
// @description Finds passages where every audio track stays below −50 dBFS for more than 2 s and deletes them, keeping 0.25 s of room tone at each edge.

const THRESHOLD_DB = -50;
const MIN_SILENCE = 2.0;
const KEEP = 0.25;          // seconds kept on each side of a removed gap
const WINDOW = 0.05;        // analysis window (seconds)

const project = sonique.project();
const rate = project.rate;
const audio = project.tracks.filter(t => t.kind === "audio");
if (audio.length === 0) throw new Error("No audio tracks.");

const windowFrames = Math.max(1, Math.round(WINDOW * rate));
const windows = Math.ceil(project.duration / WINDOW);
const threshold = Math.pow(10, THRESHOLD_DB / 20);
const loud = new Uint8Array(windows);

// Mark every window in which any channel of any track exceeds the threshold (RMS).
const BLOCK_WINDOWS = 400;
for (const track of audio) {
    for (let ch = 0; ch < track.channels; ch++) {
        for (let w0 = 0; w0 < windows; w0 += BLOCK_WINDOWS) {
            const count = Math.min(BLOCK_WINDOWS, windows - w0);
            const x = sonique.samples.read(track.id, ch, (w0 * windowFrames) / rate, count * windowFrames);
            for (let w = 0; w < count; w++) {
                let sum = 0;
                for (let i = w * windowFrames; i < (w + 1) * windowFrames; i++) sum += x[i] * x[i];
                if (Math.sqrt(sum / windowFrames) > threshold) loud[w0 + w] = 1;
            }
        }
    }
}

// Collect silent runs longer than MIN_SILENCE.
const gaps = [];
let runStart = -1;
for (let w = 0; w <= windows; w++) {
    const silent = w < windows && loud[w] === 0;
    if (silent && runStart < 0) runStart = w;
    if (!silent && runStart >= 0) {
        const start = runStart * WINDOW, end = Math.min(w * WINDOW, project.duration);
        if (end - start > MIN_SILENCE) gaps.push({ start: start + KEEP, end: end - KEEP });
        runStart = -1;
    }
}

// Delete from the end backwards so earlier times stay valid.
let removed = 0;
for (let i = gaps.length - 1; i >= 0; i--) {
    sonique.select(gaps[i].start, gaps[i].end);
    sonique.run(sonique.core.delete);
    removed += gaps[i].end - gaps[i].start;
}

sonique.selectNone();
console.log(`Removed ${gaps.length} silence(s), ${removed.toFixed(1)} s in total.`);
gaps.length;
