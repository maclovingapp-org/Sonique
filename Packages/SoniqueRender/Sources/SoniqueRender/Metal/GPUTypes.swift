import Foundation

// Swift mirrors of the structs in `ShaderSource`. Every field is a 16-byte SIMD4 so the Swift
// and MSL layouts match without packing rules. All geometry is in view points (y down); the
// shaders convert to pixels with `Viewport.scale` for analytic anti-aliasing.

/// Per-frame constants.
struct Viewport {
    /// x, y: view size in points; z: backing scale; w: animation time (seconds).
    var data: SIMD4<Float>
}

/// Rect kinds understood by the rect fragment shader.
enum RectKind: Float {
    case fill = 0
    case ring = 1
    case shadow = 2
    case shimmer = 3
}

/// An instanced rounded rectangle (fills, rings, soft shadows, shimmer, circles).
struct RectInstance {
    /// x, y, width, height (points).
    var rect: SIMD4<Float>
    /// Straight-alpha color.
    var color: SIMD4<Float>
    /// Corner radii: top-left, top-right, bottom-right, bottom-left.
    var radii: SIMD4<Float>
    /// x: kind, y: quad outset, z: ring width / shadow blur, w: clip corner radius.
    var params: SIMD4<Float>
    /// Clip rect (x, y, w, h); width ≤ 0 disables clipping.
    var clip: SIMD4<Float>

    static let noClip = SIMD4<Float>(0, 0, 0, 0)

    init(_ r: SIMD4<Float>, color: SIMD4<Float>, radii: SIMD4<Float> = .zero, kind: RectKind = .fill, outset: Float = 0, width: Float = 0, clip: SIMD4<Float> = noClip, clipRadius: Float = 0) {
        rect = r
        self.color = color
        self.radii = radii
        params = SIMD4(kind.rawValue, outset, width, clipRadius)
        self.clip = clip
    }
}

/// An instanced anti-aliased line segment (capsule).
struct SegmentInstance {
    /// p0.x, p0.y, p1.x, p1.y.
    var ends: SIMD4<Float>
    var color: SIMD4<Float>
    /// x: width (points), y: clip corner radius.
    var params: SIMD4<Float>
    var clip: SIMD4<Float>
}

/// Per-draw constants for one clip channel's waveform columns.
struct WaveDraw {
    /// x of column 0, column width, channel area top, channel area height (points).
    var geom: SIMD4<Float>
    /// Amplitude scale (`AmplitudeScale.shaderParams`).
    var scale: SIMD4<Float>
    var color: SIMD4<Float>
    var rmsColor: SIMD4<Float>
    var clip: SIMD4<Float>
    /// x: clip corner radius, y: show RMS (0/1).
    var extra: SIMD4<Float>
}

/// Per-draw constants for one spectrogram tile.
struct SpectrogramDraw {
    /// Tile x, channel area top, tile width, channel area height (points).
    var rect: SIMD4<Float>
    var clip: SIMD4<Float>
    /// Scale index, min Hz, max Hz, Hz per FFT bin.
    var freq: SIMD4<Float>
    /// Gain dB, range dB, high boost dB/decade, colormap row v coordinate.
    var tone: SIMD4<Float>
    /// Bins per row, rows, clip corner radius, opacity.
    var tex: SIMD4<Float>
}

extension SIMD4 where Scalar == Float {
    /// Rect helper from CoreGraphics values.
    @inline(__always) static func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> SIMD4<Float> {
        SIMD4(Float(x), Float(y), Float(w), Float(h))
    }
}
