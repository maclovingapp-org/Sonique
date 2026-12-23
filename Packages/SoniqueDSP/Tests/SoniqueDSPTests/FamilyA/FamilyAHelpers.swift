import Foundation
import Testing
@testable import SoniqueDSP

/// Helpers shared by the family-A effect tests.
enum FA {
    static let sr = 48_000.0

    #if DEBUG
    static let isRelease = false
    #else
    static let isRelease = true
    #endif

    static func descriptor(_ id: String) throws -> EffectDescriptor {
        try #require(EffectRegistry.descriptor(id: id), "missing descriptor \(id)")
    }

    /// Descriptor defaults overridden by `values`.
    static func params(_ id: String, _ values: [String: Double] = [:]) throws -> EffectParameters {
        var p = try descriptor(id).defaultParameters
        for (k, v) in values { p.set(k, v) }
        return p
    }

    /// Runs a descriptor's destructive (offline) processor.
    static func offline(_ id: String, _ values: [String: Double] = [:], _ input: [[Float]], chunk: Int = 4096,
                        context: EffectContext = EffectContext()) throws -> [[Float]] {
        let d = try descriptor(id)
        return try Signal.run(d.makeOffline(try params(id, values)), input, sampleRate: sr, chunk: chunk, context: context)
    }

    /// Runs a real-time processor with a cycling pattern of block sizes (no latency
    /// compensation), feeding `extra` zero frames after the input.
    static func realtime(_ p: any RealtimeProcessor, _ input: [[Float]], blocks: [Int], extra: Int = 0) -> [[Float]] {
        let channels = input.count
        let frames = (input.first?.count ?? 0) + extra
        p.prepare(sampleRate: sr, maximumFrames: 4096, channelCount: channels)
        p.reset()
        let buffers = input.map { ch -> UnsafeMutablePointer<Float> in
            let b = UnsafeMutablePointer<Float>.allocate(capacity: max(frames, 1))
            b.initialize(repeating: 0, count: max(frames, 1))
            b.update(from: ch, count: ch.count)
            return b
        }
        defer { buffers.forEach { $0.deallocate() } }
        let table = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: max(channels, 1))
        defer { table.deallocate() }
        var pos = 0, b = 0
        while pos < frames {
            let n = min(blocks[b % blocks.count], frames - pos)
            b += 1
            for c in 0..<channels { table[c] = buffers[c] + pos }
            p.process(UnsafePointer(table), channelCount: channels, frameCount: n)
            pos += n
        }
        return buffers.map { Array(UnsafeBufferPointer(start: $0, count: frames)) }
    }

    static func maxAbs(_ x: [Float]) -> Float { x.reduce(0) { max($0, abs($1)) } }

    static func rms(_ x: ArraySlice<Float>) -> Double {
        guard !x.isEmpty else { return 0 }
        return (x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(x.count)).squareRoot()
    }

    static func db(_ x: Double) -> Double { 20 * log10(max(x, 1e-30)) }

    /// RMS gain (dB) of a steady sine through an offline effect, measured on the second half.
    static func sineGainDB(_ id: String, _ values: [String: Double], frequency: Double, frames: Int = 48_000) throws -> Double {
        let x = Signal.sine(frequency, sampleRate: sr, count: frames, amplitude: 0.5)
        let y = try offline(id, values, [x])[0]
        let half = frames / 2
        return db(rms(y[half...]) / rms(x[half...]))
    }

    /// Deterministic white noise in [−amplitude, amplitude).
    static func noise(_ count: Int, amplitude: Float, seed: UInt64 = 7) -> [Float] {
        var r = FastRandom(seed: seed)
        return (0..<count).map { _ in r.bipolar() * amplitude }
    }

    /// Deterministic Gaussian noise with standard deviation `sigma`.
    static func gaussian(_ count: Int, sigma: Double, seed: UInt64 = 11) -> [Float] {
        var r = FastRandom(seed: seed)
        return (0..<count).map { _ in Float(r.gaussian() * sigma) }
    }
}
