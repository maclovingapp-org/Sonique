import Foundation
import SoniqueCore

/// Spectrogram colormaps. Each map is a list of sRGB control points interpolated linearly;
/// `lut` bakes 256 entries that the spectrogram shader samples from a texture row.
///
/// Roseus data: dofuuz/roseus (Audacity's default spectrogram map, MIT). Viridis and Magma:
/// matplotlib (CC0). Both subsampled every 8th entry, which is visually lossless.
public enum Colormap {
    public typealias Map = SpectrogramSettings.Colormap

    /// All maps in texture-row order.
    static let order: [Map] = [.roseus, .colorClassic, .grayscale, .inverseGrayscale, .viridis, .magma, .sonique]

    /// Texture row of a map.
    static func row(of map: Map) -> Int { order.firstIndex(of: map) ?? 0 }

    /// Color at `t` in 0…1 (clamped). Alpha is always 1.
    public static func rgba(_ map: Map, _ t: Float) -> SIMD4<Float> {
        let pts = points(map)
        guard pts.count > 1 else { return SIMD4(pts.first ?? .zero, 1) }
        let x = min(max(t.isFinite ? t : 0, 0), 1) * Float(pts.count - 1)
        let i = min(Int(x), pts.count - 2)
        let f = x - Float(i)
        let c = pts[i] + (pts[i + 1] - pts[i]) * f
        return SIMD4(c, 1)
    }

    /// 256 RGBA8 entries for a map.
    public static func lut(_ map: Map) -> [SIMD4<UInt8>] {
        (0..<256).map { i in
            let c = rgba(map, Float(i) / 255)
            return SIMD4(UInt8((c.x * 255).rounded()), UInt8((c.y * 255).rounded()), UInt8((c.z * 255).rounded()), 255)
        }
    }

    /// Relative luminance (WCAG, linearized sRGB) of a color.
    public static func luminance(_ c: SIMD4<Float>) -> Float {
        func lin(_ v: Float) -> Float { v <= 0.040_45 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.x) + 0.7152 * lin(c.y) + 0.0722 * lin(c.z)
    }

    static func points(_ map: Map) -> [SIMD3<Float>] {
        switch map {
        case .roseus: roseus
        case .colorClassic: classic
        case .grayscale: [SIMD3(1, 1, 1), SIMD3(0, 0, 0)]
        case .inverseGrayscale: [SIMD3(0, 0, 0), SIMD3(1, 1, 1)]
        case .viridis: viridis
        case .magma: magma
        case .sonique: sonique
        }
    }

    /// Audacity's classic gradient: light grey → light blue → violet → red → white.
    private static let classic: [SIMD3<Float>] = [
        SIMD3(0.75, 0.75, 0.75), SIMD3(0.30, 0.60, 1.00), SIMD3(0.90, 0.10, 0.90), SIMD3(1.00, 0.00, 0.00), SIMD3(1.00, 1.00, 1.00),
    ]

    /// Sonique: near-black → deep indigo → accent indigo → magenta → pink → white.
    private static let sonique: [SIMD3<Float>] = [
        SIMD3(0.020, 0.016, 0.050), SIMD3(0.090, 0.070, 0.260), SIMD3(0.200, 0.180, 0.620), SIMD3(0.357, 0.373, 0.937),
        SIMD3(0.560, 0.330, 0.900), SIMD3(0.780, 0.320, 0.840), SIMD3(0.950, 0.450, 0.800), SIMD3(1.000, 0.700, 0.880),
        SIMD3(1.000, 0.880, 0.960), SIMD3(1.000, 1.000, 1.000),
    ]

    private static let roseus: [SIMD3<Float>] = [
        SIMD3(0.004528, 0.004341, 0.004307), SIMD3(0.010593, 0.027331, 0.032799), SIMD3(0.008989, 0.062840, 0.091521),
        SIMD3(0.002382, 0.094010, 0.158711), SIMD3(0.001309, 0.119106, 0.232397), SIMD3(0.024043, 0.137305, 0.309888),
        SIMD3(0.081541, 0.147858, 0.387501), SIMD3(0.147065, 0.150413, 0.460852), SIMD3(0.217242, 0.145267, 0.525380),
        SIMD3(0.290487, 0.133581, 0.577017), SIMD3(0.365102, 0.117540, 0.612846), SIMD3(0.439442, 0.100647, 0.631513),
        SIMD3(0.512041, 0.088067, 0.633311), SIMD3(0.581698, 0.085913, 0.619926), SIMD3(0.647476, 0.097787, 0.593999),
        SIMD3(0.708682, 0.122209, 0.558616), SIMD3(0.764805, 0.155559, 0.516912), SIMD3(0.815455, 0.195160, 0.471781),
        SIMD3(0.860295, 0.239613, 0.425771), SIMD3(0.898993, 0.288222, 0.381152), SIMD3(0.931188, 0.340576, 0.340149),
        SIMD3(0.956478, 0.396314, 0.305477), SIMD3(0.974431, 0.455025, 0.281067), SIMD3(0.984653, 0.516168, 0.272560),
        SIMD3(0.986907, 0.579019, 0.286137), SIMD3(0.981341, 0.642606, 0.325420), SIMD3(0.968873, 0.705658, 0.389718),
        SIMD3(0.951732, 0.766595, 0.475429), SIMD3(0.934146, 0.823608, 0.577591), SIMD3(0.922820, 0.874884, 0.689832),
        SIMD3(0.926405, 0.919031, 0.803590), SIMD3(0.953044, 0.955732, 0.907359), SIMD3(0.997930, 0.983217, 0.976920),
    ]

    private static let viridis: [SIMD3<Float>] = [
        SIMD3(0.267004, 0.004874, 0.329415), SIMD3(0.277018, 0.050344, 0.375715), SIMD3(0.282327, 0.094955, 0.417331),
        SIMD3(0.282884, 0.135920, 0.453427), SIMD3(0.278826, 0.175490, 0.483397), SIMD3(0.270595, 0.214069, 0.507052),
        SIMD3(0.258965, 0.251537, 0.524736), SIMD3(0.244972, 0.287675, 0.537260), SIMD3(0.229739, 0.322361, 0.545706),
        SIMD3(0.214298, 0.355619, 0.551184), SIMD3(0.199430, 0.387607, 0.554642), SIMD3(0.185556, 0.418570, 0.556753),
        SIMD3(0.172719, 0.448791, 0.557885), SIMD3(0.160665, 0.478540, 0.558115), SIMD3(0.149039, 0.508051, 0.557250),
        SIMD3(0.137770, 0.537492, 0.554906), SIMD3(0.127568, 0.566949, 0.550556), SIMD3(0.120565, 0.596422, 0.543611),
        SIMD3(0.120638, 0.625828, 0.533488), SIMD3(0.132268, 0.655014, 0.519661), SIMD3(0.157851, 0.683765, 0.501686),
        SIMD3(0.196571, 0.711827, 0.479221), SIMD3(0.246070, 0.738910, 0.452024), SIMD3(0.304148, 0.764704, 0.419943),
        SIMD3(0.369214, 0.788888, 0.382914), SIMD3(0.440137, 0.811138, 0.340967), SIMD3(0.515992, 0.831158, 0.294279),
        SIMD3(0.595839, 0.848717, 0.243329), SIMD3(0.678489, 0.863742, 0.189503), SIMD3(0.762373, 0.876424, 0.137064),
        SIMD3(0.845561, 0.887322, 0.099702), SIMD3(0.926106, 0.897330, 0.104071), SIMD3(0.993248, 0.906157, 0.143936),
    ]

    private static let magma: [SIMD3<Float>] = [
        SIMD3(0.001462, 0.000466, 0.013866), SIMD3(0.013708, 0.011771, 0.068667), SIMD3(0.039608, 0.031090, 0.133515),
        SIMD3(0.074257, 0.052017, 0.202660), SIMD3(0.113094, 0.065492, 0.276784), SIMD3(0.159018, 0.068354, 0.352688),
        SIMD3(0.211718, 0.061992, 0.418647), SIMD3(0.265447, 0.060237, 0.461840), SIMD3(0.316654, 0.071690, 0.485380),
        SIMD3(0.366012, 0.090314, 0.497960), SIMD3(0.414709, 0.110431, 0.504662), SIMD3(0.463508, 0.129893, 0.507652),
        SIMD3(0.512831, 0.148179, 0.507648), SIMD3(0.562866, 0.165368, 0.504692), SIMD3(0.613617, 0.181811, 0.498536),
        SIMD3(0.664915, 0.198075, 0.488836), SIMD3(0.716387, 0.214982, 0.475290), SIMD3(0.767398, 0.233705, 0.457755),
        SIMD3(0.816914, 0.255895, 0.436461), SIMD3(0.863320, 0.283729, 0.412403), SIMD3(0.904281, 0.319610, 0.388137),
        SIMD3(0.937221, 0.364929, 0.368567), SIMD3(0.960949, 0.418323, 0.359630), SIMD3(0.976690, 0.476226, 0.364466),
        SIMD3(0.986700, 0.535582, 0.382210), SIMD3(0.992785, 0.594891, 0.410283), SIMD3(0.996096, 0.653659, 0.446213),
        SIMD3(0.997325, 0.711848, 0.488154), SIMD3(0.996898, 0.769591, 0.534892), SIMD3(0.995131, 0.827052, 0.585701),
        SIMD3(0.992440, 0.884330, 0.640099), SIMD3(0.989434, 0.941470, 0.697519), SIMD3(0.987053, 0.991438, 0.749504),
    ]
}
