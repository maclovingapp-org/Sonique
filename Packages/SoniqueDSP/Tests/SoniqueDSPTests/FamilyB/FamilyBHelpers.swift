import Foundation
import Testing
@testable import SoniqueDSP

/// Signal helpers for the creative-effects (family B) suites.
enum FB {
    static let sr = 48_000.0

    static var isRelease: Bool {
        #if DEBUG
        false
        #else
        true
        #endif
    }

    static func sine(_ hz: Double, seconds: Double, amplitude: Float = 0.5, sampleRate: Double = sr) -> [Float] {
        Signal.sine(hz, sampleRate: sampleRate, count: Int(seconds * sampleRate), amplitude: amplitude)
    }

    static func noise(count: Int, amplitude: Float, seed: UInt64 = 7) -> [Float] {
        var r = FastRandom(seed: seed)
        return (0..<count).map { _ in amplitude * Float(r.gaussian()) }
    }

    static func rms(_ x: ArraySlice<Float>) -> Double {
        guard !x.isEmpty else { return 0 }
        return (x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(x.count)).squareRoot()
    }

    static func db(_ x: Double) -> Double { 20 * log10(max(x, 1e-12)) }

    /// Amplitude of the `hz` component (single-bin DFT over the slice).
    static func toneLevel(_ x: ArraySlice<Float>, hz: Double, sampleRate: Double = sr) -> Double {
        var re = 0.0, im = 0.0
        let w = 2 * Double.pi * hz / sampleRate
        for (i, v) in x.enumerated() {
            let win = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(x.count))
            re += Double(v) * cos(w * Double(i)) * win
            im -= Double(v) * sin(w * Double(i)) * win
        }
        return 4 * (re * re + im * im).squareRoot() / Double(x.count)
    }

    static func pitch(_ x: ArraySlice<Float>, sampleRate: Double = sr) -> Double {
        PitchDetector.detect(Array(x), sampleRate: sampleRate)?.frequency ?? 0
    }

    static func correlation(_ a: [Float], _ b: [Float]) -> Double {
        let n = min(a.count, b.count)
        var ab = 0.0, aa = 0.0, bb = 0.0
        for i in 0..<n {
            ab += Double(a[i]) * Double(b[i])
            aa += Double(a[i]) * Double(a[i])
            bb += Double(b[i]) * Double(b[i])
        }
        return ab / max((aa * bb).squareRoot(), 1e-30)
    }

    static func descriptor(_ id: String) throws -> EffectDescriptor {
        try #require(EffectRegistry.descriptor(id: id), "missing \(id)")
    }

    /// Runs a registered effect offline with parameter overrides.
    static func apply(_ id: String, _ input: [[Float]], _ overrides: [String: Double] = [:], chunk: Int = 4096, context: EffectContext = EffectContext()) throws -> [[Float]] {
        let d = try descriptor(id)
        var p = d.defaultParameters
        for (k, v) in overrides { p.set(k, v) }
        return try Signal.run(d.makeOffline(p.normalized(for: d.params)), input, chunk: chunk, context: context)
    }

    static func processor(_ id: String, _ overrides: [String: Double] = [:]) throws -> any OfflineProcessor {
        let d = try descriptor(id)
        var p = d.defaultParameters
        for (k, v) in overrides { p.set(k, v) }
        return d.makeOffline(p.normalized(for: d.params))
    }

    /// Runs a real-time processor directly with the given sequence of block sizes.
    static func runRealtime(_ rt: any RealtimeProcessor, _ input: [[Float]], blocks: [Int]) -> [[Float]] {
        let channels = input.count
        let frames = input[0].count
        rt.prepare(sampleRate: sr, maximumFrames: 4096, channelCount: channels)
        rt.reset()
        var out = input
        var pos = 0
        var bi = 0
        let bufs = (0..<channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: 4096) }
        defer { bufs.forEach { $0.deallocate() } }
        while pos < frames {
            let n = min(blocks[bi % blocks.count], frames - pos)
            bi += 1
            for c in 0..<channels { input[c].withUnsafeBufferPointer { bufs[c].update(from: $0.baseAddress! + pos, count: n) } }
            bufs.withUnsafeBufferPointer { table in rt.process(table.baseAddress!, channelCount: channels, frameCount: n) }
            for c in 0..<channels { for i in 0..<n { out[c][pos + i] = bufs[c][i] } }
            pos += n
        }
        return out
    }
}
