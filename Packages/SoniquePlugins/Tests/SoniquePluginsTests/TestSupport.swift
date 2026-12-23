import Accelerate
import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniquePlugins

/// Apple's built-in units used as fixtures (present on every macOS install).
enum Fixtures {
    static let delay = AudioUnitComponentID("aufx", "dely", "appl")
    static let lowpass = AudioUnitComponentID("aufx", "lpas", "appl")
    static let reverb = AudioUnitComponentID("aufx", "rvb2", "appl")
    static let limiter = AudioUnitComponentID("aufx", "lmtr", "appl")
    static let sampleDelay = AudioUnitComponentID("aufx", "sdly", "appl")
    static let peakLimiter = limiter
    static let speech = AudioUnitComponentID("augn", "ttsp", "appl")

    /// AULowpass parameter addresses (AudioUnitParameters.h).
    static let lowpassCutoff: AUParameterAddressValue = 0
    static let lowpassResonance: AUParameterAddressValue = 1
    /// AUSampleDelay: delay time in frames.
    static let sampleDelayFrames: AUParameterAddressValue = 0

    typealias AUParameterAddressValue = UInt64

    static func reference(_ id: AudioUnitComponentID, state: Data? = nil) -> AudioUnitReference {
        AudioUnitReference(type: id.type, subtype: id.subtype, manufacturer: id.manufacturer, name: id.rawValue, manufacturerName: "Apple", state: state)
    }

    /// Loads a unit out of process; nil (test skipped) when the environment cannot host Audio Units.
    static func load(_ id: AudioUnitComponentID, policy: AudioUnitLoadingPolicy = .outOfProcess) async -> AudioUnitHost? {
        do {
            return try await AudioUnitHost.load(id, policy: policy)
        } catch {
            Issue.record("Could not load \(id): \(error.localizedDescription)", severity: .warning)
            return nil
        }
    }
}

enum Signal {
    static func sine(_ hz: Double, sampleRate: Double = 48_000, count: Int, amplitude: Float = 0.5) -> [Float] {
        (0..<count).map { amplitude * Float(sin(2 * .pi * hz * Double($0) / sampleRate)) }
    }

    static func rms(_ x: ArraySlice<Float>) -> Float {
        guard !x.isEmpty else { return 0 }
        var r: Float = 0
        x.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress.unsafelyUnwrapped, 1, &r, vDSP_Length($0.count)) }
        return r
    }

    static func db(_ x: Float) -> Double { 20 * log10(Double(max(x, 1e-12))) }

    /// Runs a real-time processor over planar input in `block`-sized calls, returning planar output.
    static func runRealtime(_ p: any RealtimeProcessor, _ input: [[Float]], block: Int) -> [[Float]] {
        var io = input
        let frames = input.first?.count ?? 0
        let channels = input.count
        let table = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: channels)
        let scratch = (0..<channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: block) }
        defer {
            table.deallocate()
            scratch.forEach { $0.deallocate() }
        }
        for c in 0..<channels { table[c] = scratch[c] }
        var pos = 0
        while pos < frames {
            let n = min(block, frames - pos)
            for c in 0..<channels { io[c].withUnsafeBufferPointer { scratch[c].update(from: $0.baseAddress.unsafelyUnwrapped + pos, count: n) } }
            p.process(UnsafePointer(table), channelCount: channels, frameCount: n)
            for c in 0..<channels { io[c].withUnsafeMutableBufferPointer { ($0.baseAddress.unsafelyUnwrapped + pos).update(from: scratch[c], count: n) } }
            pos += n
        }
        return io
    }

    /// Runs an offline processor over `input` in chunks (mirrors SoniqueDSP's test helper).
    static func runOffline(_ p: any OfflineProcessor, _ input: [[Float]], sampleRate: Double = 48_000, chunk: Int = 4096, totalFrames: Int? = nil) throws -> [[Float]] {
        let frames = input.first?.count ?? 0
        try p.prepare(format: AudioFormatInfo(sampleRate: sampleRate, channelCount: max(input.count, 1), totalFrames: Int64(totalFrames ?? frames)), context: EffectContext())
        var out = AudioOutput(channelCount: p.outputChannelCount ?? max(input.count, 1))
        var pos = 0
        while pos < frames {
            let n = min(chunk, frames - pos)
            let ptrs = input.map { ch in ch.withUnsafeBufferPointer { UnsafeBufferPointer(rebasing: $0[pos..<(pos + n)]) } }
            try p.process(AudioChunk(channels: ptrs, frameCount: n, startFrame: Int64(pos)), into: &out)
            pos += n
        }
        try p.finish(into: &out)
        return out.channels
    }
}
