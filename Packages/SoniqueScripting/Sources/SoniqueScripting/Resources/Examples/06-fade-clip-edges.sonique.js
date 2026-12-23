// @name Fade all clip edges
// @description Applies a short fade-in and fade-out to both ends of every clip, removing clicks at edit points.

const FADE_SECONDS = 0.01;   // 10 ms; never more than a quarter of the clip

let fades = 0;
for (const track of sonique.tracks.list()) {
    if (track.kind !== "audio") continue;
    for (const clip of track.clips) {
        const length = Math.min(FADE_SECONDS, (clip.end - clip.start) / 4);
        if (length <= 0) continue;
        sonique.select(clip.start, clip.start + length, [track.id]);
        sonique.effect("fadeIn");
        sonique.select(clip.end - length, clip.end, [track.id]);
        sonique.effect("fadeOut");
        fades += 2;
    }
}

sonique.selectNone();
console.log(`Applied ${fades} fade(s).`);
