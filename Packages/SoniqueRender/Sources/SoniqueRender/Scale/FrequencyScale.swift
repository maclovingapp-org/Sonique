import CoreGraphics
import Foundation
import SoniqueCore

/// Maps frequencies to vertical positions for every spectrogram scale (linear, log, mel, bark,
/// ERB, period). The UI uses it for the Hz ruler and for spectral selection; the spectrogram
/// fragment shader mirrors the same formulas (`ShaderSource.frequencyScale`).
///
/// Positions are normalized 0 (bottom, `minHz`) … 1 (top, `maxHz`); `y` values are measured
/// from the top of the area, matching flipped AppKit/SwiftUI coordinates.
public struct FrequencyScale: Sendable, Hashable {
    public typealias Kind = SpectrogramSettings.Scale

    public var kind: Kind
    public var minHz: Double
    public var maxHz: Double

    /// Log and period scales need a positive lower bound; it is clamped to ≥ 1 Hz for all scales.
    public init(kind: Kind, minHz: Double, maxHz: Double) {
        self.kind = kind
        let lo = max(1, min(minHz, maxHz))
        self.minHz = lo
        self.maxHz = max(lo + 1, max(minHz, maxHz))
    }

    /// Scale for a track's settings; `maxHz` is clamped to the Nyquist frequency.
    public init(_ settings: SpectrogramSettings, sampleRate: Double) {
        self.init(kind: settings.scale, minHz: settings.minFrequency, maxHz: min(settings.maxFrequency, sampleRate / 2))
    }

    /// Scale-space value of a frequency (monotonic increasing in `hz`).
    @inline(__always) public static func warp(_ hz: Double, _ kind: Kind) -> Double {
        switch kind {
        case .linear: hz
        case .logarithmic: log(max(hz, 1e-6))
        case .mel: 2595 * log10(1 + hz / 700)
        case .bark: 26.81 * hz / (1960 + hz) - 0.53
        case .erb: 21.4 * log10(1 + 0.004_37 * hz)
        case .period: -1 / max(hz, 1e-6)
        }
    }

    /// Inverse of `warp`.
    @inline(__always) public static func unwarp(_ v: Double, _ kind: Kind) -> Double {
        switch kind {
        case .linear: v
        case .logarithmic: exp(v)
        case .mel: 700 * (pow(10, v / 2595) - 1)
        case .bark: 1960 * (v + 0.53) / (26.28 - v)
        case .erb: (pow(10, v / 21.4) - 1) / 0.004_37
        case .period: -1 / min(v, -1e-12)
        }
    }

    /// Shader index of a scale kind.
    static func shaderIndex(_ kind: Kind) -> Int32 {
        switch kind {
        case .linear: 0
        case .logarithmic: 1
        case .mel: 2
        case .bark: 3
        case .erb: 4
        case .period: 5
        }
    }

    /// Normalized position (0 = bottom/minHz, 1 = top/maxHz). Not clamped.
    public func position(forHz hz: Double) -> Double {
        let a = Self.warp(minHz, kind), b = Self.warp(maxHz, kind)
        return (Self.warp(hz, kind) - a) / (b - a)
    }

    /// Frequency at a normalized position.
    public func hz(forPosition p: Double) -> Double {
        let a = Self.warp(minHz, kind), b = Self.warp(maxHz, kind)
        return Self.unwarp(a + p * (b - a), kind)
    }

    /// y from the top of an area of `height` points.
    public func y(forHz hz: Double, height: CGFloat) -> CGFloat {
        CGFloat(1 - position(forHz: hz)) * height
    }

    /// Frequency at y (from the top) in an area of `height` points.
    public func hz(forY y: CGFloat, height: CGFloat) -> Double {
        guard height > 0 else { return minHz }
        return hz(forPosition: 1 - Double(y / height))
    }

    /// Static convenience matching `y(forHz:height:)`.
    public static func y(forHz hz: Double, scale: Kind, minHz: Double, maxHz: Double, height: CGFloat) -> CGFloat {
        FrequencyScale(kind: scale, minHz: minHz, maxHz: maxHz).y(forHz: hz, height: height)
    }

    /// Static convenience matching `hz(forY:height:)`.
    public static func hz(forY y: CGFloat, scale: Kind, minHz: Double, maxHz: Double, height: CGFloat) -> Double {
        FrequencyScale(kind: scale, minHz: minHz, maxHz: maxHz).hz(forY: y, height: height)
    }

    /// A ruler tick.
    public struct Tick: Sendable, Hashable {
        public var hz: Double
        /// y from the top of the area.
        public var y: CGFloat
        /// Powers of ten (and the range ends) are major.
        public var isMajor: Bool
    }

    /// "Nice" frequencies for a vertical ruler, at least `minSpacing` points apart.
    /// Major ticks (1·10ᵏ) win over 2·10ᵏ and 5·10ᵏ, which win over finer steps.
    public func ticks(height: CGFloat, minSpacing: CGFloat = 18) -> [Tick] {
        guard height > 0 else { return [] }
        var candidates: [(hz: Double, priority: Int)] = []
        var decade = pow(10, floor(log10(minHz)))
        while decade <= maxHz * 10 {
            for (m, pr) in [(1.0, 0), (5.0, 1), (2.0, 2), (3.0, 3), (4.0, 3), (6.0, 3), (7.0, 3), (8.0, 3), (9.0, 3), (1.5, 4), (2.5, 4)] {
                let f = m * decade
                if f >= minHz && f <= maxHz { candidates.append((f, pr)) }
            }
            decade *= 10
        }
        candidates.sort { $0.priority != $1.priority ? $0.priority < $1.priority : $0.hz < $1.hz }
        var accepted: [Tick] = []
        for c in candidates {
            let y = self.y(forHz: c.hz, height: height)
            if accepted.allSatisfy({ abs($0.y - y) >= minSpacing }) {
                accepted.append(Tick(hz: c.hz, y: y, isMajor: c.priority == 0))
            }
        }
        return accepted.sorted { $0.hz < $1.hz }
    }

    /// Short label for a ruler tick ("440", "1.5k", "20k").
    public static func label(forHz hz: Double) -> String {
        if hz >= 1000 {
            let k = hz / 1000
            return k == k.rounded() ? "\(Int(k))k" : String(format: "%.1fk", k)
        }
        return hz == hz.rounded() ? "\(Int(hz))" : String(format: "%.1f", hz)
    }
}
