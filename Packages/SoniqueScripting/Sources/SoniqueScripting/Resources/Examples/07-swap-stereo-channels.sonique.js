// @name Swap stereo channels via samples API
// @description Exchanges the left and right channels of every stereo track, block by block, with the Float32Array sample API.

const BLOCK_SECONDS = 10;

const project = sonique.project();
const blockFrames = Math.round(BLOCK_SECONDS * project.rate);
let swapped = 0;

for (const track of project.tracks) {
    if (track.kind !== "audio" || track.channels !== 2) continue;
    const end = track.clips.reduce((m, c) => Math.max(m, c.end), 0);
    for (let t = 0; t < end; t += BLOCK_SECONDS) {
        const frames = Math.min(blockFrames, Math.ceil((end - t) * project.rate));
        const left = sonique.samples.read(track.id, 0, t, frames);
        const right = sonique.samples.read(track.id, 1, t, frames);
        sonique.samples.write(track.id, 0, t, right);
        sonique.samples.write(track.id, 1, t, left);
    }
    swapped++;
    console.log(`Swapped channels of “${track.name}”.`);
}

if (swapped === 0) console.warn("No stereo tracks found.");
