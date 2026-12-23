// @name Normalize each clip separately
// @description Normalizes every clip on every audio track to its own −1 dB peak, one clip at a time.
//
// Whole-selection Normalize uses one gain for everything selected. This script selects each clip
// on its own track and normalizes it individually, so quiet and loud clips end up at the same peak.

const PEAK_DB = -1;

const project = sonique.project();
let count = 0;

for (const track of project.tracks) {
    if (track.kind !== "audio") continue;
    for (const clip of track.clips) {
        sonique.select(clip.start, clip.end, [track.id]);
        sonique.effect("normalize", { peakLevel: PEAK_DB, removeDCOffset: true, applyGain: true });
        count++;
    }
}

sonique.selectNone();
console.log(`Normalized ${count} clip(s) to ${PEAK_DB} dBFS.`);
