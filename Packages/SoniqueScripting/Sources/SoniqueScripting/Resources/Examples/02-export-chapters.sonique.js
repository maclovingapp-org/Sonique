// @name Split by labels and export chapters
// @description Exports one file per chapter, using region labels (or point labels as chapter starts) for names and boundaries.
//
// Region labels (start < end) become chapters as they are. Point labels mark where each chapter
// starts; a chapter runs to the next label or the end of the project. Files are numbered and named
// after the label text and carry title / track-number metadata.

const FORMAT = "m4a";           // wav, flac, mp3, m4a, ogg, opus…
const EXPORT_OPTIONS = { bitRate: 192 };

const project = sonique.project();
const labels = sonique.labels.list();
if (labels.length === 0) {
    throw new Error("Add labels first: one per chapter (Edit ▸ Labels ▸ Add Label at Selection).");
}

// Build the chapter list.
const regions = labels.filter(l => l.end > l.start);
let chapters;
if (regions.length === labels.length) {
    chapters = regions.map(l => ({ start: l.start, end: l.end, title: l.text }));
} else {
    chapters = labels.map((l, i) => ({
        start: l.start,
        end: i + 1 < labels.length ? labels[i + 1].start : project.duration,
        title: l.text
    }));
}
chapters = chapters.filter(c => c.end - c.start > 0.01);

const folder = sonique.chooseFolder("Choose a folder for the chapter files");
if (!folder) throw new Error("No folder chosen.");

function safeName(text) {
    const cleaned = String(text).replace(/[\/:\\?%*|"<>]/g, "-").trim();
    return cleaned.length > 0 ? cleaned : "Chapter";
}

const width = String(chapters.length).length;
chapters.forEach((chapter, i) => {
    const number = String(i + 1).padStart(width, "0");
    const path = `${folder}/${number} ${safeName(chapter.title)}.${FORMAT}`;
    sonique.select(chapter.start, chapter.end);
    const written = sonique.export(path, FORMAT, Object.assign({}, EXPORT_OPTIONS, {
        range: "selection",
        metadata: { title: chapter.title || `Chapter ${i + 1}`, trackNumber: i + 1 }
    }));
    console.log(`Exported ${written}`);
});

console.log(`Exported ${chapters.length} chapter(s).`);
