import Foundation
import SoniqueCore

/// Colors used by the timeline content layer. All values are straight-alpha sRGB in 0…1.
public struct RenderPalette: Sendable, Hashable {
    /// Behind everything (gaps between lanes).
    public var background: SIMD4<Float>
    public var laneBackground: SIMD4<Float>
    public var laneBackgroundSelected: SIMD4<Float>
    /// Lane and channel separators; grid lines use it scaled by emphasis.
    public var separator: SIMD4<Float>
    public var selectionTint: SIMD4<Float>
    /// Accent (selected-clip ring, spectral selection).
    public var accent: SIMD4<Float>
    /// Clipping indicators.
    public var clipping: SIMD4<Float>
    /// Blended into the waveform color for the RMS band.
    public var rmsTint: SIMD4<Float>
    /// Wash over a lane that is recording.
    public var recordingTint: SIMD4<Float>
    /// Clips are solid blocks of their colour with a light waveform, and a selected clip's title strip is light
    /// (the app's look). Off: tinted bodies, as in the light and dark palettes.
    public var solidClips = false

    public init(
        background: SIMD4<Float>, laneBackground: SIMD4<Float>, laneBackgroundSelected: SIMD4<Float>, separator: SIMD4<Float>,
        selectionTint: SIMD4<Float>, accent: SIMD4<Float>, clipping: SIMD4<Float>, rmsTint: SIMD4<Float>, recordingTint: SIMD4<Float>,
        solidClips: Bool = false
    ) {
        self.solidClips = solidClips
        self.background = background
        self.laneBackground = laneBackground
        self.laneBackgroundSelected = laneBackgroundSelected
        self.separator = separator
        self.selectionTint = selectionTint
        self.accent = accent
        self.clipping = clipping
        self.rmsTint = rmsTint
        self.recordingTint = recordingTint
    }

    /// Light appearance (accent indigo #5B5FEF).
    public static let light = RenderPalette(
        background: .rgb(0xECECF0),
        laneBackground: .rgb(0xF7F7FA),
        laneBackgroundSelected: .rgb(0xEEEEFB),
        separator: .rgb(0x000000, alpha: 0.12),
        selectionTint: .rgb(0x5B5FEF, alpha: 0.18),
        accent: .rgb(0x5B5FEF),
        clipping: .rgb(0xFF3B30),
        rmsTint: .rgb(0xFFFFFF, alpha: 0.45),
        recordingTint: .rgb(0xFF3B30, alpha: 0.06)
    )

    /// Dark appearance (accent indigo #7C80FF).
    public static let dark = RenderPalette(
        background: .rgb(0x151518),
        laneBackground: .rgb(0x1E1E22),
        laneBackgroundSelected: .rgb(0x25253A),
        separator: .rgb(0xFFFFFF, alpha: 0.10),
        selectionTint: .rgb(0x7C80FF, alpha: 0.24),
        accent: .rgb(0x7C80FF),
        clipping: .rgb(0xFF453A),
        rmsTint: .rgb(0xFFFFFF, alpha: 0.35),
        recordingTint: .rgb(0xFF453A, alpha: 0.08)
    )

    /// The app's timeline: near-black lanes, solid coloured clips, the record red for the recording wash.
    public static let noir = RenderPalette(
        background: .rgb(0x0F0F11),
        laneBackground: .rgb(0x0F0F11),
        laneBackgroundSelected: .rgb(0x17171A),
        separator: .rgb(0xFFFFFF, alpha: 0.08),
        selectionTint: .rgb(0xFFFFFF, alpha: 0.24),
        accent: .rgb(0xF5F5F7),
        clipping: .rgb(0xFF3B30),
        rmsTint: .rgb(0xFFFFFF, alpha: 0.45),
        recordingTint: .rgb(0xF03E33, alpha: 0.10),
        solidClips: true
    )

    /// Increased-contrast variant of a palette (stronger separators and tints).
    public func highContrast() -> RenderPalette {
        var p = self
        p.separator.w = min(1, separator.w * 2.5)
        p.selectionTint.w = min(1, selectionTint.w * 1.6)
        return p
    }

    /// Display color for a clip color swatch (`.track` resolves to the track color).
    public static func color(for clip: ClipColor, track: TrackColor) -> SIMD4<Float> {
        switch clip {
        case .track: color(for: track)
        case .indigo: color(for: TrackColor.indigo)
        case .blue: color(for: TrackColor.blue)
        case .teal: color(for: TrackColor.teal)
        case .green: color(for: TrackColor.green)
        case .yellow: color(for: TrackColor.yellow)
        case .orange: color(for: TrackColor.orange)
        case .red: color(for: TrackColor.red)
        case .pink: color(for: TrackColor.pink)
        case .purple: color(for: TrackColor.purple)
        case .graphite: color(for: TrackColor.graphite)
        }
    }

    /// Display color for a track color swatch. Deep enough for light titles and waveforms on top.
    public static func color(for track: TrackColor) -> SIMD4<Float> {
        switch track {
        case .indigo: .rgb(0x5A5ED0)
        case .blue: .rgb(0x3B76B8)
        case .cyan: .rgb(0x1792AE)
        case .teal: .rgb(0x0E9A8A)
        case .green: .rgb(0x16A03A)
        case .lime: .rgb(0x62A018)
        case .yellow: .rgb(0xC8A312)
        case .orange: .rgb(0xC97A34)
        case .red: .rgb(0xC6473F)
        case .pink: .rgb(0xBE4C8C)
        case .purple: .rgb(0x6C50D8)
        case .graphite: .rgb(0x6E6E76)
        }
    }

    /// The light tint of a clip colour: its waveform, and a selected clip's title strip.
    public static func tint(_ clip: SIMD4<Float>, _ amount: Float = 0.72) -> SIMD4<Float> {
        clip.mixed(with: SIMD4(1, 1, 1, 1), amount).withAlpha(1)
    }
}

extension SIMD4 where Scalar == Float {
    /// Color from a 0xRRGGBB literal.
    public static func rgb(_ hex: UInt32, alpha: Float = 1) -> SIMD4<Float> {
        SIMD4(Float((hex >> 16) & 0xFF) / 255, Float((hex >> 8) & 0xFF) / 255, Float(hex & 0xFF) / 255, alpha)
    }

    /// Linear blend of RGB toward `other` by `t` (alpha taken from self).
    @inline(__always) func mixed(with other: SIMD4<Float>, _ t: Float) -> SIMD4<Float> {
        let rgb = SIMD3(x, y, z) + (SIMD3(other.x, other.y, other.z) - SIMD3(x, y, z)) * t
        return SIMD4(rgb.x, rgb.y, rgb.z, w)
    }

    /// Composites self (straight alpha) over an opaque color.
    @inline(__always) func over(_ base: SIMD4<Float>) -> SIMD4<Float> {
        var c = base.mixed(with: self, w)
        c.w = 1
        return c
    }

    @inline(__always) func withAlpha(_ a: Float) -> SIMD4<Float> { SIMD4(x, y, z, a) }
}
