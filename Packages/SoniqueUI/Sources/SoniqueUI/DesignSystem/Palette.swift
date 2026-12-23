import AppKit
import SoniqueCore
import SoniqueRender
import SwiftUI

/// The user's track and clip colour swatches (chrome colours are `Noir` tokens).
public enum SoniquePalette {
    /// Track colour swatch: the same colours the regions are drawn in.
    public static func nsColor(_ c: TrackColor) -> NSColor { ns(RenderPalette.color(for: c)) }

    private static func ns(_ c: SIMD4<Float>) -> NSColor {
        NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: CGFloat(c.w))
    }

    public static func color(_ c: TrackColor) -> Color { Color(nsColor: nsColor(c)) }

    /// Clip colour, falling back to the track colour.
    public static func nsColor(_ c: ClipColor, track: TrackColor) -> NSColor { ns(RenderPalette.color(for: c, track: track)) }

    /// Converts an NSColor (resolved for `appearance`) to linear-ish RGBA floats for Metal.
    public static func rgba(_ color: NSColor, appearance: NSAppearance? = nil, alpha: Float? = nil) -> SIMD4<Float> {
        var out = SIMD4<Float>(0, 0, 0, 1)
        let resolve = {
            let c = color.usingColorSpace(.sRGB) ?? color
            out = SIMD4(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), alpha ?? Float(c.alphaComponent))
        }
        if let appearance { appearance.performAsCurrentDrawingAppearance(resolve) } else { resolve() }
        return out
    }
}

extension TrackColor {
    public var displayName: String { rawValue.capitalized }
}
