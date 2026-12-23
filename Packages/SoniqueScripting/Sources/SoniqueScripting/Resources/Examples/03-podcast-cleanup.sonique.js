// @name Batch podcast cleanup
// @description High-pass 80 Hz, noise suppression, compression, loudness to −16 LUFS and a −1 dBTP limiter — on this project or on a batch of files.
//
// With FILES empty the chain is applied to the current project. Put absolute paths in FILES (or set
// ASK_FOR_FILES) to process several recordings: each is opened, cleaned and exported next to the
// original with "-clean" appended.

const FILES = [];
const ASK_FOR_FILES = false;
const OUTPUT_FORMAT = "wav";

function cleanup() {
    sonique.selectAll();
    sonique.effect("highPass", { frequency: 80, rolloff: 24 });
    sonique.effect("noiseSuppression", { amount: 12 });
    sonique.effect("compressor", { threshold: -20, ratio: 3, attack: 10, release: 150, knee: 6, makeupGain: 0 });
    sonique.effect("loudnessNormalization", { target: -16, mode: "lufs", truePeakCeiling: -1 });
    sonique.effect("limiter", { ceiling: -1, truePeak: true, lookahead: 5, release: 50 });
}

const files = FILES.slice();
if (ASK_FOR_FILES) {
    let file;
    while ((file = sonique.chooseFile("Add a recording (Cancel to start)", ["wav", "aiff", "m4a", "mp3", "flac"]))) {
        files.push(file);
    }
}

if (files.length === 0) {
    cleanup();
    console.log("Cleaned up the current project.");
} else {
    files.forEach((path, i) => {
        console.log(`[${i + 1}/${files.length}] ${path}`);
        sonique.open(path);
        cleanup();
        const out = path.replace(/\.[^./]+$/, "") + "-clean." + OUTPUT_FORMAT;
        sonique.export(out, OUTPUT_FORMAT, { bitDepth: 24 });
        console.log(`  → ${out}`);
    });
    console.log(`Processed ${files.length} file(s).`);
}
