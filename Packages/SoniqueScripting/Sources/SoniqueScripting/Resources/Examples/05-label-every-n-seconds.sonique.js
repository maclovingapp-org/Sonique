// @name Label every N seconds
// @description Adds a point label every N seconds across the project (like Regular Interval Labels), numbered and time-stamped.

const INTERVAL_SECONDS = 30;
const PREFIX = "Marker";

const project = sonique.project();
if (project.duration <= 0) throw new Error("The project is empty.");

function stamp(seconds) {
    const m = Math.floor(seconds / 60);
    const s = Math.floor(seconds % 60);
    return `${m}:${String(s).padStart(2, "0")}`;
}

let n = 0;
for (let t = 0; t < project.duration; t += INTERVAL_SECONDS) {
    n++;
    sonique.labels.add(t, t, `${PREFIX} ${n} (${stamp(t)})`);
}

console.log(`Added ${n} label(s), one every ${INTERVAL_SECONDS} s.`);
