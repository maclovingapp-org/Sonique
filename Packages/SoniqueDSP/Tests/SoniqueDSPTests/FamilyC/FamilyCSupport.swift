import Foundation
import Testing
@testable import SoniqueDSP

/// Helpers for the generator/analyzer (family C) tests.
enum FamilyC {
    struct MissingDescriptor: Error { let id: String }

    static func descriptor(_ id: String) throws -> EffectDescriptor {
        guard let d = EffectRegistry.descriptor(id: id) else { throw MissingDescriptor(id: id) }
        return d
    }

    static func parameters(_ d: EffectDescriptor, _ values: [String: ParamValue]) -> EffectParameters {
        var p = d.defaultParameters
        for (k, v) in values { p[k] = v }
        return p.normalized(for: d.params)
    }

    /// Frames of a generator's intrinsic duration.
    static func intrinsicFrames(_ id: String, _ values: [String: ParamValue] = [:], sampleRate: Double = 48_000) throws -> Int? {
        let d = try descriptor(id)
        guard let seconds = d.intrinsicDuration?(parameters(d, values), sampleRate) else { return nil }
        return Int((seconds * sampleRate).rounded())
    }

    /// Runs a generator over `frames` zero-filled frames.
    static func generate(_ id: String, _ values: [String: ParamValue] = [:], frames: Int, channels: Int = 1, sampleRate: Double = 48_000,
                         chunk: Int = 4096, context: EffectContext = EffectContext()) throws -> [[Float]] {
        let d = try descriptor(id)
        let p = d.makeOffline(parameters(d, values))
        let zeros = Array(repeating: [Float](repeating: 0, count: frames), count: channels)
        return try Signal.run(p, zeros, sampleRate: sampleRate, chunk: chunk, context: context)
    }

    /// Runs an analyzer; returns its report and the (expected empty) audio output.
    static func analyze(_ id: String, _ values: [String: ParamValue] = [:], _ input: [[Float]], sampleRate: Double = 48_000,
                        chunk: Int = 4096) throws -> (report: AnalysisReport?, output: [[Float]]) {
        let d = try descriptor(id)
        let p = d.makeOffline(parameters(d, values))
        let out = try Signal.run(p, input, sampleRate: sampleRate, chunk: chunk)
        return (p.report(), out)
    }

    static func line(_ report: AnalysisReport?, _ label: String) -> String? {
        report?.lines.first { $0.label == label }?.value
    }

    /// Power of `x` at `frequency` (Goertzel), normalized by length².
    static func goertzel(_ x: ArraySlice<Float>, frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        let coeff = 2 * cos(w)
        var s1 = 0.0, s2 = 0.0
        for v in x {
            let s = Double(v) + coeff * s1 - s2
            s2 = s1
            s1 = s
        }
        let p = s1 * s1 + s2 * s2 - coeff * s1 * s2
        return p / Double(x.count * x.count)
    }

    /// Frequency estimate from rising zero crossings (with linear interpolation).
    static func zeroCrossingFrequency(_ x: ArraySlice<Float>, sampleRate: Double) -> Double {
        var crossings = [Double]()
        var prev = x.first ?? 0
        var i = x.startIndex + 1
        while i < x.endIndex {
            let v = x[i]
            if prev < 0 && v >= 0 {
                let frac = Double(-prev / (v - prev))
                crossings.append(Double(i - 1) + frac)
            }
            prev = v
            i += 1
        }
        guard crossings.count > 1, let first = crossings.first, let last = crossings.last else { return 0 }
        return Double(crossings.count - 1) * sampleRate / (last - first)
    }

    /// Averaged power spectrum (linear, per bin) with a Blackman-Harris window, 50 % overlap.
    static func averagedPower(_ x: [Float], size: Int) -> [Double] {
        let fft = RealFFT(size: size)
        let w = WindowFunction.blackmanHarris.make(size: size)
        var acc = [Double](repeating: 0, count: size / 2 + 1)
        var buf = [Float](repeating: 0, count: size)
        var p = [Float](repeating: 0, count: size / 2 + 1)
        var start = 0
        var windows = 0
        while start + size <= x.count {
            for i in 0..<size { buf[i] = x[start + i] * w[i] }
            fft.powerSpectrum(buf, into: &p)
            for k in acc.indices { acc[k] += Double(p[k]) }
            windows += 1
            start += size / 2
        }
        return acc.map { $0 / Double(max(windows, 1)) }
    }

    /// Mean power of `spectrum` bins between `lo` and `hi` Hz.
    static func bandPower(_ spectrum: [Double], lo: Double, hi: Double, size: Int, sampleRate: Double) -> Double {
        let a = Int(lo * Double(size) / sampleRate), b = Int(hi * Double(size) / sampleRate)
        let slice = spectrum[a...b]
        return slice.reduce(0, +) / Double(slice.count)
    }

    static func peak(_ x: ArraySlice<Float>) -> Float { x.reduce(0) { max($0, abs($1)) } }
}
