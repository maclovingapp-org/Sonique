import Foundation

/// How an Audacity parameter value becomes a Sonique parameter value.
enum AudacityConversion: Sendable {
    case number
    case bool
    case text
    /// Multiply a number (seconds → milliseconds is `.scale(1000)`).
    case scale(Double)
    /// Linear ratio → dB (Amplify's `Ratio`).
    case linearToDB
    /// Percent change of frequency → semitones (Change Pitch's `Percentage`).
    case percentToSemitones
    /// "dB12" → 12 (filter roll-off choices).
    case stripDBPrefix
    /// Normalized Audacity choice → Sonique choice; values not listed are lowercased.
    case choice([String: String])
}

/// Maps one Audacity parameter.
struct AudacityParam: Sendable {
    let target: String
    let conversion: AudacityConversion
    init(_ target: String, _ conversion: AudacityConversion = .number) {
        self.target = target
        self.conversion = conversion
    }
}

/// Special handling some commands need beyond renaming parameters.
enum AudacitySpecial: Sendable {
    /// `Select`: time range plus optional track selection (emits up to two steps).
    case select
    /// `Silence`: the generator when `Duration` is given, else Edit ▸ Silence Audio.
    case silence
    /// `LoudnessNormalization`: `NormalizeTo` picks LUFS or RMS and the matching level.
    case loudness
    /// `FilterCurve` / `GraphicEq` / `Equalization`: `f0…fn` / `v0…vn` pairs → curve points.
    case curve
}

/// Maps one Audacity macro command to a Sonique command.
struct AudacityRule: Sendable {
    let names: [String]
    let target: String
    let params: [String: AudacityParam]
    let fixed: [String: CommandValue]
    /// Keep unmapped parameters (lower-camel-cased) and let `ParameterResolver` match them.
    let passThrough: Bool
    let special: AudacitySpecial?
    let note: String?

    init(_ names: [String], _ target: String, _ params: [String: AudacityParam] = [:], fixed: [String: CommandValue] = [:],
         passThrough: Bool = false, special: AudacitySpecial? = nil, note: String? = nil) {
        self.names = names
        self.target = target
        self.params = params
        self.fixed = fixed
        self.passThrough = passThrough
        self.special = special
        self.note = note
    }
}

/// The best-effort table of Audacity macro commands Sonique understands.
enum AudacityCommandMap {
    static let relativeTo: AudacityConversion = .choice([
        "projectstart": "projectStart", "project": "projectStart", "projectend": "projectEnd",
        "selectionstart": "selectionStart", "selection": "selectionStart", "selectionend": "selectionEnd",
    ])
    private static let rolloff: [String: AudacityParam] = ["frequency": AudacityParam("frequency"), "rolloff": AudacityParam("rolloff", .stripDBPrefix)]
    private static let mode: AudacityConversion = .choice(["set": "set", "add": "add", "remove": "remove"])

    static let rules: [AudacityRule] = [
        // Selection
        AudacityRule(["Select"], CoreCommandID.selectRange, special: .select),
        AudacityRule(["SelectTime"], CoreCommandID.selectRange, ["start": AudacityParam("start"), "end": AudacityParam("end"), "relativeto": AudacityParam("relativeTo", relativeTo)]),
        AudacityRule(["SelectTracks"], CoreCommandID.selectTracks, ["track": AudacityParam("trackIndex"), "trackcount": AudacityParam("trackCount"), "mode": AudacityParam("mode", mode)]),
        AudacityRule(["SelectAll"], CoreCommandID.selectAll),
        AudacityRule(["SelectNone"], CoreCommandID.selectNone),
        // Edit
        AudacityRule(["Undo"], CoreCommandID.undo), AudacityRule(["Redo"], CoreCommandID.redo),
        AudacityRule(["Cut"], CoreCommandID.cut), AudacityRule(["Copy"], CoreCommandID.copy),
        AudacityRule(["Paste"], CoreCommandID.paste), AudacityRule(["Delete"], CoreCommandID.delete),
        AudacityRule(["Duplicate"], CoreCommandID.duplicate), AudacityRule(["SplitCut"], CoreCommandID.splitCut),
        AudacityRule(["SplitDelete"], CoreCommandID.splitDelete), AudacityRule(["Trim"], CoreCommandID.trimAudio),
        AudacityRule(["Split"], CoreCommandID.split), AudacityRule(["SplitNew"], CoreCommandID.splitNew),
        AudacityRule(["Join"], CoreCommandID.join), AudacityRule(["Disjoin"], CoreCommandID.detachAtSilences),
        AudacityRule(["Silence"], CoreCommandID.silenceAudio, special: .silence),
        // Labels & tracks
        AudacityRule(["AddLabel"], CoreCommandID.addLabel),
        AudacityRule(["NewMonoTrack"], CoreCommandID.addTrack, fixed: ["kind": "audio", "channels": 1]),
        AudacityRule(["NewStereoTrack"], CoreCommandID.addTrack, fixed: ["kind": "audio", "channels": 2]),
        AudacityRule(["NewLabelTrack"], CoreCommandID.addTrack, fixed: ["kind": "label"]),
        AudacityRule(["MixAndRender"], CoreCommandID.mixAndRender),
        AudacityRule(["StereoToMono"], CoreCommandID.stereoToMono),
        // Files & transport
        AudacityRule(["Export2"], CoreCommandID.exportAudio, ["filename": AudacityParam("path", .text), "numchannels": AudacityParam("channels")]),
        AudacityRule(["ExportMp3"], CoreCommandID.exportAudio, fixed: ["format": "mp3"]),
        AudacityRule(["ExportWav"], CoreCommandID.exportAudio, fixed: ["format": "wav"]),
        AudacityRule(["ExportOgg"], CoreCommandID.exportAudio, fixed: ["format": "ogg"]),
        AudacityRule(["ExportFLAC"], CoreCommandID.exportAudio, fixed: ["format": "flac"]),
        AudacityRule(["ExportAiff"], CoreCommandID.exportAudio, fixed: ["format": "aiff"]),
        AudacityRule(["ExportOpus"], CoreCommandID.exportAudio, fixed: ["format": "opus"]),
        AudacityRule(["ExportMultiple"], CoreCommandID.exportMultiple),
        AudacityRule(["ExportLabels"], CoreCommandID.exportLabels),
        AudacityRule(["Import2"], CoreCommandID.importAudio, ["filename": AudacityParam("path", .text)]),
        AudacityRule(["SaveProject2", "Save"], CoreCommandID.save, note: "Saves the current project in place."),
        AudacityRule(["Play", "PlayStop"], CoreCommandID.play), AudacityRule(["Stop"], CoreCommandID.stop),
        // Volume & compression
        AudacityRule(["Amplify"], CoreCommandID.amplify, ["ratio": AudacityParam("gain", .linearToDB), "allowclipping": AudacityParam("allowClipping", .bool)]),
        AudacityRule(["Normalize"], CoreCommandID.normalize, [
            "peaklevel": AudacityParam("peakLevel"), "applygain": AudacityParam("applyGain", .bool),
            "removedcoffset": AudacityParam("removeDCOffset", .bool), "stereoindependent": AudacityParam("stereoIndependent", .bool),
        ]),
        AudacityRule(["LoudnessNormalization"], CoreCommandID.loudnessNormalization, [
            "stereoindependent": AudacityParam("stereoIndependent", .bool), "dualmono": AudacityParam("dualMono", .bool),
        ], special: .loudness),
        AudacityRule(["Compressor", "LegacyCompressor"], CoreCommandID.compressor, [
            "threshold": AudacityParam("threshold"), "ratio": AudacityParam("ratio"),
            "attacktime": AudacityParam("attack", .scale(1000)), "releasetime": AudacityParam("release", .scale(1000)),
            "attackms": AudacityParam("attack"), "releasems": AudacityParam("release"), "kneewidth": AudacityParam("knee"),
            "kneewidthdb": AudacityParam("knee"), "makeupgain": AudacityParam("makeupGain"), "makeupgaindb": AudacityParam("makeupGain"),
            "lookaheadms": AudacityParam("lookahead"), "thresholddb": AudacityParam("threshold"),
        ]),
        AudacityRule(["Limiter", "LegacyLimiter"], CoreCommandID.limiter, [
            "thresh": AudacityParam("ceiling"), "makeup": AudacityParam("ceiling"), "makeuptargetdb": AudacityParam("ceiling"),
            "gainl": AudacityParam("inputGain"), "hold": AudacityParam("release"), "releasems": AudacityParam("release"),
            "lookaheadms": AudacityParam("lookahead"),
        ]),
        // Fading
        AudacityRule(["FadeIn"], CoreCommandID.fadeIn), AudacityRule(["FadeOut"], CoreCommandID.fadeOut),
        // EQ & filters
        AudacityRule(["HighPassFilter", "High-passFilter"], CoreCommandID.highPass, rolloff),
        AudacityRule(["LowPassFilter", "Low-passFilter"], CoreCommandID.lowPass, rolloff),
        AudacityRule(["NotchFilter"], CoreCommandID.notch, ["frequency": AudacityParam("frequency"), "q": AudacityParam("q")]),
        AudacityRule(["BassAndTreble", "BassTreble"], CoreCommandID.bassTreble, ["bass": AudacityParam("bass"), "treble": AudacityParam("treble"), "gain": AudacityParam("gain")]),
        AudacityRule(["FilterCurve", "GraphicEq", "Equalization"], CoreCommandID.filterCurveEQ, special: .curve),
        // Noise & repair
        AudacityRule(["NoiseReduction"], CoreCommandID.noiseReduction, note: "Needs a noise profile: capture one with Get Noise Profile before running."),
        AudacityRule(["NoiseGate"], CoreCommandID.noiseGate, ["threshold": AudacityParam("threshold")], passThrough: true),
        AudacityRule(["ClickRemoval"], CoreCommandID.clickRemoval, ["threshold": AudacityParam("threshold"), "width": AudacityParam("width")]),
        AudacityRule(["ClipFix"], CoreCommandID.clipFix, ["threshold": AudacityParam("threshold"), "gain": AudacityParam("gain")]),
        AudacityRule(["Repair"], CoreCommandID.repair),
        AudacityRule(["TruncateSilence"], CoreCommandID.truncateSilence, [
            "threshold": AudacityParam("threshold"), "minimum": AudacityParam("minimum"), "truncate": AudacityParam("truncateTo"),
            "compress": AudacityParam("compress"), "independent": AudacityParam("independent", .bool),
            "action": AudacityParam("action", .choice(["truncatedetectedsilence": "truncate", "compressexcesssilence": "compress", "0": "truncate", "1": "compress"])),
        ]),
        // Delay & reverb
        AudacityRule(["Echo"], CoreCommandID.echo, ["delay": AudacityParam("delay"), "decay": AudacityParam("decay")]),
        AudacityRule(["Reverb"], CoreCommandID.reverb, [
            "roomsize": AudacityParam("roomSize"), "delay": AudacityParam("preDelay"), "reverberance": AudacityParam("reverberance"),
            "hfdamping": AudacityParam("damping"), "wetgain": AudacityParam("wetGain"), "drygain": AudacityParam("dryGain"),
            "stereowidth": AudacityParam("stereoWidth"), "wetonly": AudacityParam("wetOnly", .bool),
        ]),
        // Pitch & tempo
        AudacityRule(["ChangePitch"], CoreCommandID.changePitch, ["percentage": AudacityParam("semitones", .percentToSemitones)]),
        AudacityRule(["ChangeTempo"], CoreCommandID.changeTempo, ["percentage": AudacityParam("percent")]),
        AudacityRule(["ChangeSpeed"], CoreCommandID.changeSpeed, ["percentage": AudacityParam("percent")]),
        AudacityRule(["Paulstretch"], CoreCommandID.paulstretch, ["stretchfactor": AudacityParam("stretchFactor"), "timeresolution": AudacityParam("timeResolution")]),
        // Modulation & special
        AudacityRule(["Phaser"], CoreCommandID.phaser, passThrough: true),
        AudacityRule(["Wahwah"], CoreCommandID.wahwah, passThrough: true),
        AudacityRule(["Tremolo"], CoreCommandID.tremolo, passThrough: true),
        AudacityRule(["Distortion"], CoreCommandID.distortion, passThrough: true),
        AudacityRule(["Reverse"], CoreCommandID.reverse), AudacityRule(["Invert"], CoreCommandID.invert),
        AudacityRule(["Repeat"], CoreCommandID.repeatAudio, ["count": AudacityParam("count")]),
        // Generators
        AudacityRule(["Tone"], CoreCommandID.tone, [
            "frequency": AudacityParam("frequency"), "amplitude": AudacityParam("amplitude"), "duration": AudacityParam("duration"),
            "waveform": AudacityParam("waveform", .choice(["sine": "sine", "square": "square", "sawtooth": "sawtooth", "squarenoalias": "square", "triangle": "triangle"])),
        ]),
        AudacityRule(["Chirp"], CoreCommandID.chirp, [
            "startfreq": AudacityParam("startFrequency"), "endfreq": AudacityParam("endFrequency"), "duration": AudacityParam("duration"),
        ], passThrough: true),
        AudacityRule(["Noise"], CoreCommandID.noise, [
            "type": AudacityParam("type", .choice(["white": "white", "pink": "pink", "brownian": "brown", "brown": "brown"])),
            "amplitude": AudacityParam("amplitude"), "duration": AudacityParam("duration"),
        ]),
        AudacityRule(["DtmfTones", "DTMFTones"], CoreCommandID.dtmf, [
            "sequence": AudacityParam("sequence", .text), "dutycycle": AudacityParam("dutyCycle"), "amplitude": AudacityParam("amplitude"),
        ]),
    ]

    /// Commands that exist in Audacity but have no Sonique macro equivalent, with the reason shown.
    static let unsupported: [String: String] = [
        "nyquistprompt": "Nyquist is not supported. Rewrite this step as a Sonique Script (Scripting ▸ Console).",
        "zoomnormal": "View commands have no effect in macros.", "zoomin": "View commands have no effect in macros.",
        "zoomout": "View commands have no effect in macros.", "fitinwindow": "View commands have no effect in macros.",
        "fitv": "View commands have no effect in macros.", "screenshot": "Use Tools ▸ Screenshot in Sonique.",
        "message": "Message boxes are not available in macros.",
    ]

    /// Rules by normalized Audacity command name.
    static let byName: [String: AudacityRule] = {
        var d = [String: AudacityRule]()
        for r in rules { for n in r.names { d[ParameterResolver.normalizedKey(n)] = r } }
        return d
    }()
}
