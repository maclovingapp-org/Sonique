import Foundation

extension CoreCommandCatalog {
    private static func fx(_ key: String, _ id: String, _ name: String, _ category: String, _ help: String, _ params: [CommandParameterInfo] = []) -> Entry {
        Entry(key: key, info: CommandInfo(id: id, name: name, category: category, help: help, parameters: params))
    }

    private static let bool = CommandParameterType.bool
    private static let number = CommandParameterType.number

    /// Canonical effect commands. Effects process the current selection; generators fill it
    /// (or insert `duration` seconds at the cursor when the selection is empty).
    static let effectEntries: [Entry] = [
        fx("amplify", CoreCommandID.amplify, "Amplify", "Volume and Compression", "Changes the volume of the selection.", [
            param("gain", "Gain", number, "Gain in dB.", default: 0, unit: "dB", min: -50, max: 50),
            param("allowClipping", "Allow Clipping", bool, "Permit peaks above 0 dBFS.", default: false),
        ]),
        fx("normalize", CoreCommandID.normalize, "Normalize", "Volume and Compression", "Scales the selection so its peak hits a target.", [
            param("peakLevel", "Peak Level", number, "Target peak in dBFS.", default: -1, unit: "dB", min: -145, max: 0),
            param("applyGain", "Normalize Peak", bool, "Apply the gain (off: only remove DC).", default: true),
            param("removeDCOffset", "Remove DC Offset", bool, "Center the waveform on 0.", default: true),
            param("stereoIndependent", "Channels Independently", bool, "Normalize each channel separately.", default: false),
        ]),
        fx("loudnessNormalization", CoreCommandID.loudnessNormalization, "Loudness Normalization", "Volume and Compression", "Normalizes perceived loudness (EBU R128) or RMS.", [
            param("target", "Target", number, "Target loudness (LUFS, or dBFS for RMS).", default: -23, unit: "LUFS", min: -145, max: 0),
            param("mode", "Mode", .choice, "Measure integrated loudness or RMS.", default: "lufs", choices: ["lufs", "rms"]),
            param("truePeakCeiling", "True Peak Ceiling", number, "Maximum true peak after gain.", default: -1, unit: "dBTP", min: -12, max: 0),
            param("stereoIndependent", "Channels Independently", bool, "Normalize channels separately.", default: false),
            param("dualMono", "Dual Mono", bool, "Treat a mono track as dual mono.", default: true),
        ]),
        fx("compressor", CoreCommandID.compressor, "Compressor", "Volume and Compression", "Reduces dynamic range.", [
            param("threshold", "Threshold", number, "Level above which gain is reduced.", default: -12, unit: "dB", min: -60, max: 0),
            param("ratio", "Ratio", number, "Compression ratio.", default: 4, unit: ":1", min: 1, max: 100),
            param("attack", "Attack", number, "Attack time.", default: 10, unit: "ms", min: 0.1, max: 1000),
            param("release", "Release", number, "Release time.", default: 100, unit: "ms", min: 1, max: 5000),
            param("knee", "Knee", number, "Knee width.", default: 6, unit: "dB", min: 0, max: 30),
            param("makeupGain", "Make-up Gain", number, "Gain after compression.", default: 0, unit: "dB", min: -30, max: 30),
            param("lookahead", "Lookahead", number, "Lookahead time.", default: 0, unit: "ms", min: 0, max: 100),
        ]),
        fx("limiter", CoreCommandID.limiter, "Limiter", "Volume and Compression", "Prevents peaks from exceeding a ceiling.", [
            param("ceiling", "Ceiling", number, "Output ceiling.", default: -1, unit: "dB", min: -30, max: 0),
            param("inputGain", "Input Gain", number, "Gain before limiting.", default: 0, unit: "dB", min: -10, max: 30),
            param("release", "Release", number, "Release time.", default: 50, unit: "ms", min: 1, max: 1000),
            param("lookahead", "Lookahead", number, "Lookahead time.", default: 5, unit: "ms", min: 0, max: 50),
            param("truePeak", "True Peak", bool, "Limit inter-sample peaks.", default: true),
        ]),
        fx("fadeIn", CoreCommandID.fadeIn, "Fade In", "Fading", "Linear fade from silence across the selection."),
        fx("fadeOut", CoreCommandID.fadeOut, "Fade Out", "Fading", "Linear fade to silence across the selection."),
        fx("highPass", CoreCommandID.highPass, "High-Pass Filter", "EQ and Filters", "Attenuates frequencies below the cutoff.", [
            param("frequency", "Frequency", number, "Cutoff frequency.", default: 80, unit: "Hz", min: 1, max: 24_000),
            param("rolloff", "Roll-off", number, "Slope: 6, 12, 24, 36 or 48 dB/octave.", default: 12, unit: "dB/oct", min: 6, max: 48),
        ]),
        fx("lowPass", CoreCommandID.lowPass, "Low-Pass Filter", "EQ and Filters", "Attenuates frequencies above the cutoff.", [
            param("frequency", "Frequency", number, "Cutoff frequency.", default: 8_000, unit: "Hz", min: 1, max: 24_000),
            param("rolloff", "Roll-off", number, "Slope: 6, 12, 24, 36 or 48 dB/octave.", default: 12, unit: "dB/oct", min: 6, max: 48),
        ]),
        fx("notch", CoreCommandID.notch, "Notch Filter", "EQ and Filters", "Removes a narrow band.", [
            param("frequency", "Frequency", number, "Center frequency.", default: 60, unit: "Hz", min: 1, max: 24_000),
            param("q", "Q", number, "Quality factor.", default: 1, min: 0.1, max: 1000),
        ]),
        fx("bassTreble", CoreCommandID.bassTreble, "Bass and Treble", "EQ and Filters", "Shelving tone controls.", [
            param("bass", "Bass", number, "Low shelf gain.", default: 0, unit: "dB", min: -30, max: 30),
            param("treble", "Treble", number, "High shelf gain.", default: 0, unit: "dB", min: -30, max: 30),
            param("gain", "Volume", number, "Output gain.", default: 0, unit: "dB", min: -30, max: 30),
        ]),
        fx("graphicEQ", CoreCommandID.graphicEQ, "Graphic EQ", "EQ and Filters", "Fixed-band equalizer."),
        fx("filterCurveEQ", CoreCommandID.filterCurveEQ, "Filter Curve EQ", "EQ and Filters", "Drawn-curve equalizer.", [
            param("curve", "Curve", .array, "Points [{x: Hz, y: dB}].")
        ]),
        fx("noiseReduction", CoreCommandID.noiseReduction, "Noise Reduction", "Noise Removal and Repair", "Spectral noise reduction using the captured noise profile.", [
            param("reduction", "Noise Reduction", number, "Attenuation of noise.", default: 12, unit: "dB", min: 0, max: 48),
            param("sensitivity", "Sensitivity", number, "Detection sensitivity.", default: 6, min: 0, max: 24),
            param("smoothing", "Frequency Smoothing", number, "Bands of smoothing.", default: 3, min: 0, max: 12),
        ]),
        fx("noiseSuppression", CoreCommandID.noiseSuppression, "Noise Suppression", "Vocal and Speech", "Speech denoiser (spectral subtraction + Wiener filter).", [
            param("amount", "Amount", number, "Maximum attenuation of noise.", default: 12, unit: "dB", min: 0, max: 40),
        ]),
        fx("noiseGate", CoreCommandID.noiseGate, "Noise Gate", "Noise Removal and Repair", "Attenuates audio below a threshold.", [
            param("threshold", "Threshold", number, "Gate threshold.", default: -40, unit: "dB", min: -96, max: 0),
        ]),
        fx("clickRemoval", CoreCommandID.clickRemoval, "Click Removal", "Noise Removal and Repair", "Removes clicks and pops.", [
            param("threshold", "Threshold", number, "Detection threshold.", default: 200, min: 0, max: 900),
            param("width", "Max Spike Width", number, "Widest click to remove.", default: 20, unit: "smp", min: 0, max: 40),
        ]),
        fx("clipFix", CoreCommandID.clipFix, "Clip Fix", "Noise Removal and Repair", "Reconstructs clipped peaks.", [
            param("threshold", "Threshold", number, "Clipping threshold (percent of full scale).", default: 95, unit: "%", min: 0, max: 100),
            param("gain", "Reduce Amplitude", number, "Gain applied afterwards.", default: -9, unit: "dB", min: -30, max: 0),
        ]),
        fx("repair", CoreCommandID.repair, "Repair", "Noise Removal and Repair", "Interpolates a short (≤ 128 samples) damaged selection."),
        fx("truncateSilence", CoreCommandID.truncateSilence, "Truncate Silence", "Special", "Shortens or compresses silent passages.", [
            param("threshold", "Threshold", number, "Level below which audio counts as silence.", default: -40, unit: "dB", min: -80, max: -20),
            param("minimum", "Minimum Duration", number, "Shortest silence to act on.", default: 0.5, unit: "s", min: 0.001, max: 10_000),
            param("action", "Action", .choice, "Truncate to a length or compress by a percentage.", default: "truncate", choices: ["truncate", "compress"]),
            param("truncateTo", "Truncate To", number, "Length silences are truncated to.", default: 0.5, unit: "s", min: 0, max: 10_000),
            param("compress", "Compress To", number, "Percentage of the original length.", default: 50, unit: "%", min: 0, max: 99.9),
            param("independent", "Truncate Tracks Independently", bool, "Detect silence per track.", default: false),
        ]),
        fx("echo", CoreCommandID.echo, "Echo", "Delay and Reverb", "Repeating echo.", [
            param("delay", "Delay", number, "Delay time.", default: 1, unit: "s", min: 0.001, max: 60),
            param("decay", "Decay", number, "Gain of each repeat.", default: 0.5, min: 0, max: 1),
        ]),
        fx("reverb", CoreCommandID.reverb, "Reverb", "Delay and Reverb", "Algorithmic room reverb.", [
            param("roomSize", "Room Size", number, "Room size.", default: 75, unit: "%", min: 0, max: 100),
            param("preDelay", "Pre-delay", number, "Pre-delay.", default: 10, unit: "ms", min: 0, max: 200),
            param("reverberance", "Reverberance", number, "Decay length.", default: 50, unit: "%", min: 0, max: 100),
            param("damping", "Damping", number, "High-frequency damping.", default: 50, unit: "%", min: 0, max: 100),
            param("wetGain", "Wet Gain", number, "Reverb level.", default: -1, unit: "dB", min: -20, max: 10),
            param("dryGain", "Dry Gain", number, "Direct level.", default: -1, unit: "dB", min: -20, max: 10),
            param("stereoWidth", "Stereo Width", number, "Width of the reverb.", default: 100, unit: "%", min: 0, max: 100),
            param("wetOnly", "Wet Only", bool, "Output only the reverb.", default: false),
        ]),
        fx("changePitch", CoreCommandID.changePitch, "Change Pitch", "Pitch and Tempo", "Changes pitch without changing tempo.", [
            param("semitones", "Semitones", number, "Pitch change in semitones.", default: 0, unit: "st", min: -24, max: 24),
        ]),
        fx("changeTempo", CoreCommandID.changeTempo, "Change Tempo", "Pitch and Tempo", "Changes tempo without changing pitch.", [
            param("percent", "Percent Change", number, "Tempo change.", default: 0, unit: "%", min: -95, max: 3000),
        ]),
        fx("changeSpeed", CoreCommandID.changeSpeed, "Change Speed and Pitch", "Pitch and Tempo", "Resamples, changing both speed and pitch.", [
            param("percent", "Percent Change", number, "Speed change.", default: 0, unit: "%", min: -99, max: 4900),
        ]),
        fx("paulstretch", CoreCommandID.paulstretch, "Paulstretch", "Pitch and Tempo", "Extreme time stretch.", [
            param("stretchFactor", "Stretch Factor", number, "Length multiplier.", default: 10, min: 1),
            param("timeResolution", "Time Resolution", number, "Window length.", default: 0.25, unit: "s", min: 0.001),
        ]),
        fx("phaser", CoreCommandID.phaser, "Phaser", "Distortion and Modulation", "Sweeping phase cancellation."),
        fx("wahwah", CoreCommandID.wahwah, "Wahwah", "Distortion and Modulation", "Sweeping band-pass filter."),
        fx("tremolo", CoreCommandID.tremolo, "Tremolo", "Distortion and Modulation", "Periodic amplitude modulation."),
        fx("distortion", CoreCommandID.distortion, "Distortion", "Distortion and Modulation", "Waveshaping distortion."),
        fx("reverse", CoreCommandID.reverse, "Reverse", "Special", "Reverses the selection."),
        fx("invert", CoreCommandID.invert, "Invert", "Special", "Flips the polarity of the selection."),
        fx("repeatAudio", CoreCommandID.repeatAudio, "Repeat", "Special", "Repeats the selection.", [
            param("count", "Repeats", number, "Number of additional copies.", default: 1, min: 1, max: 1000),
        ]),
        fx("tone", CoreCommandID.tone, "Tone", "Generators", "Generates a periodic tone.", [
            param("waveform", "Waveform", .choice, "Wave shape.", default: "sine", choices: ["sine", "square", "sawtooth", "triangle"]),
            param("frequency", "Frequency", number, "Frequency.", default: 440, unit: "Hz", min: 1, max: 24_000),
            param("amplitude", "Amplitude", number, "Linear amplitude.", default: 0.8, min: 0, max: 1),
            param("duration", "Duration", number, "Length when nothing is selected.", default: 30, unit: "s", min: 0),
        ]),
        fx("noise", CoreCommandID.noise, "Noise", "Generators", "Generates noise.", [
            param("type", "Noise Type", .choice, "Spectrum.", default: "white", choices: ["white", "pink", "brown"]),
            param("amplitude", "Amplitude", number, "Linear amplitude.", default: 0.8, min: 0, max: 1),
            param("duration", "Duration", number, "Length when nothing is selected.", default: 30, unit: "s", min: 0),
        ]),
        fx("chirp", CoreCommandID.chirp, "Chirp", "Generators", "Generates a frequency sweep.", [
            param("startFrequency", "Start Frequency", number, "Start frequency.", default: 440, unit: "Hz"),
            param("endFrequency", "End Frequency", number, "End frequency.", default: 1320, unit: "Hz"),
            param("duration", "Duration", number, "Length when nothing is selected.", default: 30, unit: "s", min: 0),
        ]),
        fx("dtmf", CoreCommandID.dtmf, "DTMF Tones", "Generators", "Generates telephone dial tones.", [
            param("sequence", "Sequence", .string, "Digits 0–9, A–D, *, #.", default: "audacity"),
            param("dutyCycle", "Duty Cycle", number, "Tone/silence ratio.", default: 55, unit: "%", min: 1, max: 99),
            param("amplitude", "Amplitude", number, "Linear amplitude.", default: 0.8, min: 0, max: 1),
        ]),
        fx("silence", CoreCommandID.silence, "Silence", "Generators", "Generates silence.", [
            param("duration", "Duration", number, "Length when nothing is selected.", default: 30, unit: "s", min: 0),
        ]),
    ]
}
