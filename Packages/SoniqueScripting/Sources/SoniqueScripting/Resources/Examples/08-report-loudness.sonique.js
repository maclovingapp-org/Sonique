// @name Report loudness of every track
// @description Prints integrated loudness (LUFS), loudness range, true peak, and sample peak / RMS for each audio track.
//
// Loudness comes from the EBU R128 analyzer (analyze.loudness); peak and RMS are computed here from
// the samples to show the sample API. Nothing in the project is changed except the selection.

const BLOCK = 1 << 18;

function dB(x) { return x > 0 ? 20 * Math.log10(x) : -Infinity; }
function fmt(x, unit) { return isFinite(x) ? `${x.toFixed(1)} ${unit}` : `−∞ ${unit}`; }

function peakAndRMS(track, rate) {
    const end = track.clips.reduce((m, c) => Math.max(m, c.end), 0);
    const total = Math.ceil(end * rate);
    let peak = 0, sum = 0, count = 0;
    for (let ch = 0; ch < track.channels; ch++) {
        for (let pos = 0; pos < total; pos += BLOCK) {
            const x = sonique.samples.read(track.id, ch, pos / rate, Math.min(BLOCK, total - pos));
            for (let i = 0; i < x.length; i++) {
                const v = Math.abs(x[i]);
                if (v > peak) peak = v;
                sum += x[i] * x[i];
            }
            count += x.length;
        }
    }
    return { peak: dB(peak), rms: count > 0 ? dB(Math.sqrt(sum / count)) : -Infinity };
}

const project = sonique.project();
const rows = [];
for (const track of project.tracks) {
    if (track.kind !== "audio") continue;
    sonique.selectAll();
    const loudness = sonique.run(sonique.core.measureLoudness, { tracks: [track.id] });
    const levels = peakAndRMS(track, project.rate);
    rows.push({ name: track.name, loudness, levels });
}

for (const r of rows) {
    console.log(`${r.name}: ${fmt(r.loudness.integrated, "LUFS")}, LRA ${fmt(r.loudness.range, "LU")}, ` +
        `true peak ${fmt(r.loudness.truePeak, "dBTP")}, peak ${fmt(r.levels.peak, "dBFS")}, RMS ${fmt(r.levels.rms, "dBFS")}`);
}
if (rows.length === 0) console.warn("No audio tracks.");
rows.length;
