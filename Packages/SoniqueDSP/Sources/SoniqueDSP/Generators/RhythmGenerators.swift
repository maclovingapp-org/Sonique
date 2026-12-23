import Foundation

extension MeasureKit {
    /// Beat count of a Rhythm Track: bars × beats per bar, or (bars = 0) enough beats to fill
    /// the "Rhythm track duration".
    static func rhythmLayout(_ p: EffectParameters, sampleRate: Double) -> RhythmLayout {
        let tempo = p.number("tempo", 120)
        let beatsPerBar = max(p.int("beatsPerBar", 4), 1)
        let bars = max(p.int("bars", 16), 0)
        let beats: Int
        if bars > 0 {
            beats = bars * beatsPerBar
        } else {
            let length = max(p.number("trackDuration", 0), 0)
            beats = Int((length / (60 / max(tempo, 1))).rounded(.up))
        }
        return RhythmLayout(sampleRate: sampleRate, tempo: tempo, beatsPerBar: beatsPerBar, beatCount: beats,
                            swing: p.number("swing", 0) / 100, offset: p.number("offset", 0))
    }

    /// Generate ▸ Rhythm Track (Audacity 3.7).
    static let rhythmTrackDescriptor = EffectDescriptor(
        id: "sonique.rhythmTrack",
        name: "Rhythm Track",
        category: .generator,
        kind: .generator,
        summary: "Generates a click track of evenly spaced beats with optional swing.",
        params: [
            ParamSpec("tempo", "Tempo", .number(min: 30, max: 300, default: 120, unit: .bpm)),
            ParamSpec("beatsPerBar", "Beats per bar", .integer(min: 1, max: 20, default: 4, unit: .beats)),
            ParamSpec("swing", "Swing amount", .number(min: -100, max: 100, default: 0, unit: .percent),
                      help: "Moves every second beat later (positive) or earlier; 100 % = triplet swing (Audacity's +1)."),
            ParamSpec("bars", "Number of bars", .integer(min: 0, max: 1000, default: 16),
                      help: "Set to zero to use the rhythm track duration instead."),
            ParamSpec("trackDuration", "Rhythm track duration", .number(min: 0, max: 36_000, default: 0, unit: .seconds),
                      help: "Used when the number of bars is zero."),
            ParamSpec("offset", "Start time offset", .number(min: 0, max: 30, default: 0, unit: .seconds)),
            ParamSpec("sound", "Beat sound", .choice(options: BeatSound.names, default: 0)),
            ParamSpec("strongPitch", "MIDI pitch of strong beat", .integer(min: 18, max: 116, default: 84)),
            ParamSpec("weakPitch", "MIDI pitch of weak beat", .integer(min: 18, max: 116, default: 80)),
        ],
        intrinsicDuration: { p, rate in
            let layout = rhythmLayout(p, sampleRate: rate)
            if p.int("bars", 16) > 0 { return max(layout.duration, 0.001) }
            return max(layout.offset + p.number("trackDuration", 0), 0.001)
        },
        offline: { p in
            GeneratorProcessor { setup, _ in
                RhythmSource(layout: rhythmLayout(p, sampleRate: setup.sampleRate), sound: BeatSound(rawValue: p.int("sound")) ?? .metronomeTick,
                             strongPitch: Double(p.int("strongPitch", 84)), weakPitch: Double(p.int("weakPitch", 80)), strongGain: 0.8, weakGain: 0.8)
            }
        })

    /// Metronome Track (Sonique): clicks at the project tempo (or a given tempo) with an
    /// accented downbeat. With "Use project tempo" on, the clicks fill the requested region.
    static let metronomeTrackDescriptor = EffectDescriptor(
        id: "sonique.metronomeTrack",
        name: "Metronome Track",
        category: .generator,
        kind: .generator,
        summary: "Generates metronome clicks at the project tempo with accented downbeats.",
        params: [
            ParamSpec("useProjectTempo", "Use project tempo", .toggle(default: true),
                      help: "Follow the project's tempo and fill the selection; turn off to set tempo and bars here."),
            ParamSpec("tempo", "Tempo", .number(min: 30, max: 300, default: 120, unit: .bpm)),
            ParamSpec("beatsPerBar", "Beats per bar", .integer(min: 1, max: 20, default: 4, unit: .beats)),
            ParamSpec("bars", "Number of bars", .integer(min: 1, max: 1000, default: 8)),
            ParamSpec("accent", "Accent downbeat", .toggle(default: true)),
            ParamSpec("sound", "Click sound", .choice(options: BeatSound.names, default: 0)),
            ParamSpec("amplitude", "Amplitude", .number(min: 0, max: 1, default: 0.8)),
        ],
        intrinsicDuration: { p, _ in
            guard !p.bool("useProjectTempo", true) else { return nil }
            let beats = Double(max(p.int("bars", 8), 1) * max(p.int("beatsPerBar", 4), 1))
            return beats * 60 / max(p.number("tempo", 120), 1)
        },
        offline: { p in
            GeneratorProcessor { setup, _ in
                let useProject = p.bool("useProjectTempo", true)
                let tempo = useProject ? setup.context.tempo : p.number("tempo", 120)
                let beatsPerBar = max(p.int("beatsPerBar", 4), 1)
                let beats: Int
                if useProject {
                    beats = Int((setup.duration / (60 / max(tempo, 1))).rounded(.up))
                } else {
                    beats = max(p.int("bars", 8), 1) * beatsPerBar
                }
                let layout = RhythmLayout(sampleRate: setup.sampleRate, tempo: tempo, beatsPerBar: beatsPerBar, beatCount: beats, swing: 0, offset: 0)
                let accent = p.bool("accent", true)
                let amp = Float(p.number("amplitude", 0.8))
                return RhythmSource(layout: layout, sound: BeatSound(rawValue: p.int("sound")) ?? .metronomeTick,
                                    strongPitch: accent ? 88 : 81, weakPitch: 81,
                                    strongGain: amp, weakGain: accent ? amp * 0.7 : amp)
            }
        })
}
