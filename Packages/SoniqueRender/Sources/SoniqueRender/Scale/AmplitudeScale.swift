import CoreGraphics
import Foundation
import SoniqueCore

/// Maps sample amplitudes to vertical positions for linear and dB waveform scales, vertical
/// zoom and the half-wave option. The waveform vertex shader mirrors `normalized(_:)`.
public struct AmplitudeScale: Sendable, Hashable {
    public var isDecibels: Bool
    /// dB shown between the centre line and full height (dB scale only).
    public var dbRange: Double
    /// Visible amplitude range is ±zoom.
    public var zoom: Double
    /// Show |amplitude| with zero at the bottom.
    public var halfWave: Bool

    public init(isDecibels: Bool = false, dbRange: Double = 60, zoom: Double = 1, halfWave: Bool = false) {
        self.isDecibels = isDecibels
        self.dbRange = max(dbRange, 1)
        self.zoom = max(zoom, 1e-6)
        self.halfWave = halfWave
    }

    public init(_ view: TrackViewSettings) {
        self.init(isDecibels: view.waveformScale == .decibels, dbRange: view.dbRange, zoom: view.verticalZoom, halfWave: view.halfWave)
    }

    /// Odd, monotonic mapping to display units where ±1 is the channel edge.
    @inline(__always) public func normalized(_ v: Float) -> Float {
        let n: Float
        if isDecibels {
            let m = abs(v)
            let db = m > 0 ? 20 * log10(m) : -Float.greatestFiniteMagnitude
            let r = Float(dbRange)
            n = (v < 0 ? -1 : 1) * max(0, (db + r) / r)
        } else {
            n = v
        }
        return n / Float(zoom)
    }

    /// Inverse of `normalized`.
    public func amplitude(forNormalized n: Double) -> Double {
        let u = n * zoom
        guard isDecibels else { return u }
        guard u != 0 else { return 0 }
        return (u < 0 ? -1 : 1) * pow(10, (abs(u) * dbRange - dbRange) / 20)
    }

    /// y (points) for an amplitude inside a channel area.
    public func y(for amplitude: Float, top: CGFloat, height: CGFloat) -> CGFloat {
        let n = CGFloat(normalized(amplitude))
        if halfWave { return top + height - abs(n) * height }
        return top + height / 2 - n * height / 2
    }

    /// Amplitude at y inside a channel area (vertical ruler, draw tool).
    public func amplitude(forY y: CGFloat, top: CGFloat, height: CGFloat) -> Double {
        guard height > 0 else { return 0 }
        let n = halfWave ? Double((top + height - y) / height) : Double((top + height / 2 - y) / (height / 2))
        return amplitude(forNormalized: n)
    }

    /// A vertical-ruler tick.
    public struct Tick: Sendable, Hashable {
        /// Linear amplitude at the tick (sign gives the half of the channel).
        public var amplitude: Double
        public var y: CGFloat
        /// "0.5", "-6", "-∞" …
        public var label: String
        public var isMajor: Bool
    }

    /// Ruler ticks for a channel area, at least `minSpacing` points apart: amplitudes on the
    /// linear scale, dBFS on the dB scale (mirrored on both halves unless half-wave).
    public func ticks(top: CGFloat, height: CGFloat, minSpacing: CGFloat = 16) -> [Tick] {
        guard height > 0 else { return [] }
        let span = halfWave ? height : height / 2
        var out: [Tick] = []
        func add(_ amp: Double, _ label: String, major: Bool) {
            let y = self.y(for: Float(amp), top: top, height: height)
            guard y >= top - 0.5, y <= top + height + 0.5 else { return }
            out.append(Tick(amplitude: amp, y: y, label: label, isMajor: major))
        }
        if isDecibels {
            let perDB = span / CGFloat(dbRange * zoom)
            let step = [3.0, 6, 12, 18, 24, 30, 48, 60].first { CGFloat($0) * perDB >= minSpacing } ?? 60
            var db = 0.0
            while db > -dbRange + 1e-9 {
                let a = pow(10, db / 20)
                let label = db == 0 ? "0" : String(format: "%.0f", db)
                add(a, label, major: db == 0)
                if !halfWave { add(-a, label, major: db == 0) }
                db -= step
            }
            add(0, "-∞", major: true)
        } else {
            let perUnit = span / CGFloat(zoom)
            let step = [0.01, 0.02, 0.05, 0.1, 0.2, 0.25, 0.5, 1].first { CGFloat($0) * perUnit >= minSpacing } ?? 1
            let n = Int((zoom / step).rounded(.down))
            for i in (halfWave ? 0 : -n)...n {
                let v = Double(i) * step
                add(v, String(format: "%g", (v * 100).rounded() / 100), major: i == 0 || abs(abs(v) - 1) < 1e-9)
            }
        }
        return out.sorted { $0.y < $1.y }
    }

    /// Shader encoding: x = mode (0 linear, 1 dB), y = dbRange, z = zoom, w = halfWave.
    var shaderParams: SIMD4<Float> {
        SIMD4(isDecibels ? 1 : 0, Float(dbRange), Float(zoom), halfWave ? 1 : 0)
    }
}
