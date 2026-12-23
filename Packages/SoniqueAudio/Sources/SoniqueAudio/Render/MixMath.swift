import Foundation
import SoniqueCore
import SoniqueDSP

/// How solo buttons combine.
public enum SoloMode: String, Codable, Sendable, CaseIterable {
    /// Only one track can be soloed; if several are flagged, the first (top) one wins.
    case exclusive
    /// Every soloed track is heard ("multi-track" solo).
    case additive
}

/// Mixer arithmetic shared by the real-time engine, offline mixdown and the UI.
public enum MixMath {
    /// Constant-power (−3 dB centre) pan law for a mono source: θ = (pan + 1)·π/4,
    /// left = cos θ, right = sin θ. `pan` is −1 (left) … +1 (right).
    public static func constantPower(pan: Double) -> (left: Double, right: Double) {
        let p = min(max(pan, -1), 1)
        let theta = (p + 1) * Double.pi / 4
        return (cos(theta), sin(theta))
    }

    /// Constant-power balance for stereo sources: the pan law above scaled by √2 and capped
    /// at unity, so centre leaves both sides untouched and hard-left mutes the right side.
    public static func balance(pan: Double) -> (left: Double, right: Double) {
        let g = constantPower(pan: pan)
        return (min(1, g.left * 2.0.squareRoot()), min(1, g.right * 2.0.squareRoot()))
    }

    /// Stereo fold-down coefficients for an N-channel track, using the SMPTE/ITU channel
    /// order (L R C LFE Ls Rs Lb Rb; 3 = L R C, 4 = quad L R Ls Rs, 5 = L R C Ls Rs,
    /// 7 = L R C LFE Ls Rs Cs). Centre and surrounds fold at −3 dB; LFE is dropped.
    public static func foldDown(channelCount n: Int) -> [(left: Double, right: Double)] {
        let h = 0.5.squareRoot()
        switch n {
        case ...1: return [(1, 1)]
        case 2: return [(1, 0), (0, 1)]
        case 3: return [(1, 0), (0, 1), (h, h)]
        case 4: return [(1, 0), (0, 1), (h, 0), (0, h)]
        case 5: return [(1, 0), (0, 1), (h, h), (h, 0), (0, h)]
        case 6: return [(1, 0), (0, 1), (h, h), (0, 0), (h, 0), (0, h)]
        case 7: return [(1, 0), (0, 1), (h, h), (0, 0), (h, 0), (0, h), (h * h, h * h)]
        default:
            var m: [(left: Double, right: Double)] = [(1, 0), (0, 1), (h, h), (0, 0), (h, 0), (0, h), (h, 0), (0, h)]
            // Channels beyond 7.1 alternate left/right at −3 dB.
            for i in 8..<n { m.append(i % 2 == 0 ? (h, 0) : (0, h)) }
            return m
        }
    }

    /// Per-channel (left, right) bus gains for a track: fader gain × pan law × fold-down.
    /// Mono tracks use the constant-power pan law; stereo and multichannel tracks use
    /// constant-power balance on the folded pair.
    public static func trackGains(channelCount: Int, gainDB: Double, pan: Double) -> [(left: Double, right: Double)] {
        let g = Decibels.toLinear(gainDB)
        if channelCount <= 1 {
            let p = constantPower(pan: pan)
            return [(p.left * g, p.right * g)]
        }
        let b = balance(pan: pan)
        return foldDown(channelCount: channelCount).map { ($0.left * b.left * g, $0.right * b.right * g) }
    }

    /// Tracks that are heard, given mute/solo flags and the solo mode.
    /// Mute always wins; when any audio track is soloed only soloed tracks are heard
    /// (in exclusive mode only the first soloed track).
    public static func audibleTracks(_ tracks: [Track], soloMode: SoloMode) -> Set<TrackID> {
        let audio = tracks.filter { $0.kind == .audio }
        let soloed = audio.filter(\.isSoloed)
        var heard: [Track]
        if soloed.isEmpty {
            heard = audio
        } else if soloMode == .exclusive, let first = soloed.first {
            heard = [first]
        } else {
            heard = soloed
        }
        heard.removeAll(where: \.isMuted)
        return Set(heard.map(\.id))
    }

    /// Equal-power crossfade gains at normalized position `x` (0 = start of the overlap).
    public static func equalPowerCrossfade(_ x: Double) -> (fadingOut: Double, fadingIn: Double) {
        let t = min(max(x, 0), 1)
        return (cos(t * Double.pi / 2), sin(t * Double.pi / 2))
    }
}
