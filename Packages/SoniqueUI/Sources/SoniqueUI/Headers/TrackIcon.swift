import SoniqueCore
import SwiftUI

/// The coloured icon of a track: an SF Symbol chosen from the track's kind and name, dark on a rounded square in
/// the track's colour.
struct TrackIcon: View {
    let track: Track
    var width: CGFloat = 34
    var height: CGFloat = 26

    /// What to draw for a name. Whole words only, so "Charter" is not a harp.
    static func symbol(name: String, kind: TrackKind) -> String {
        switch kind {
        case .label: return "flag.fill"
        case .time: return "metronome.fill"
        case .audio: break
        }
        let words = Set(name.lowercased().split { !$0.isLetter }.map(String.init))
        func any(_ list: String...) -> Bool { !words.isDisjoint(with: list) }
        if any("voice", "vocal", "vocals", "vox", "host", "guest", "narrator", "narration", "interview", "speech", "dialog", "dialogue", "singer", "mic") { return "music.mic" }
        if any("guitar", "guitars", "bass", "ukulele", "banjo") { return "guitars.fill" }
        if any("piano", "keys", "synth", "organ", "rhodes", "pad") { return "pianokeys.inverse" }
        if any("drum", "drums", "kick", "snare", "hat", "hats", "beat", "percussion", "loop") { return "square.grid.3x2.fill" }
        if any("music", "song", "theme", "jingle", "intro", "outro") { return "music.note" }
        if any("sfx", "fx", "effects", "foley", "noise", "ambience", "atmosphere", "room") { return "speaker.wave.2.fill" }
        return "waveform"
    }

    var body: some View {
        RoundedRectangle(cornerRadius: Noir.radiusTag + 1, style: .continuous)
            .fill(SoniquePalette.color(track.color))
            .overlay {
                Image(systemName: Self.symbol(name: track.name, kind: track.kind))
                    .font(.system(size: height * 0.58, weight: .semibold))
                    .foregroundStyle(Color.black.opacity(0.78))
            }
            .frame(width: width, height: height)
            .accessibilityHidden(true)
    }
}
