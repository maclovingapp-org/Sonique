// @name Generate a test tone sequence
// @description Creates a new track with one-second sine tones at octave frequencies from 63 Hz to 16 kHz, separated by silence and labelled.

const FREQUENCIES = [63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
const TONE_SECONDS = 1;
const GAP_SECONDS = 0.5;
const AMPLITUDE = 0.5;   // −6 dBFS

const trackId = sonique.tracks.add("audio", "Test tones", 1);
let t = 0;

for (const hz of FREQUENCIES) {
    sonique.select(t, t + TONE_SECONDS, [trackId]);
    sonique.effect("tone", { waveform: "sine", frequency: hz, amplitude: AMPLITUDE });
    sonique.labels.add(t, t + TONE_SECONDS, hz >= 1000 ? `${hz / 1000} kHz` : `${hz} Hz`);
    t += TONE_SECONDS + GAP_SECONDS;
}

sonique.selectNone();
console.log(`Generated ${FREQUENCIES.length} tones over ${t.toFixed(1)} s.`);
