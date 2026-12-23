import Accelerate
import Foundation

/// Invert: flips the polarity of every sample.
public final class Invert: OfflineProcessor {
    public init() {}

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {}

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        output.appendFrames(count: chunk.frameCount) { c, dst in
            vDSP_vneg(chunk.channels[min(c, chunk.channels.count - 1)].base, 1, dst.base, 1, vDSP_Length(chunk.frameCount))
        }
    }
}

/// Reverse: plays the selection backwards. The selection is buffered and emitted in `finish`.
public final class Reverse: OfflineProcessor {
    private var buffer: [[Float]] = []

    public init() {}

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        buffer = Array(repeating: [], count: max(format.channelCount, 1))
        for c in buffer.indices { buffer[c].reserveCapacity(Int(format.totalFrames)) }
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        for c in buffer.indices { buffer[c].append(contentsOf: chunk.channels[min(c, chunk.channels.count - 1)]) }
    }

    public func finish(into output: inout AudioOutput) throws {
        for c in buffer.indices {
            let n = buffer[c].count
            buffer[c].withMutableBase { vDSP_vrvrs($0, 1, vDSP_Length(n)) }
            output.append(channel: c, buffer[c])
        }
        buffer = []
    }
}

/// Repeat: appends `count` further copies of the selection (length × (count + 1)).
public final class Repeat: OfflineProcessor {
    private let count: Int
    private var buffer: [[Float]] = []

    public init(count: Int) { self.count = max(count, 0) }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        buffer = Array(repeating: [], count: max(format.channelCount, 1))
        for c in buffer.indices { buffer[c].reserveCapacity(Int(format.totalFrames)) }
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        output.append(chunk)
        guard count > 0 else { return }
        for c in buffer.indices { buffer[c].append(contentsOf: chunk.channels[min(c, chunk.channels.count - 1)]) }
    }

    public func finish(into output: inout AudioOutput) throws {
        for _ in 0..<count {
            for c in buffer.indices { output.append(channel: c, buffer[c]) }
        }
        buffer = []
    }
}

/// Gain Staging helper (Sonique extra): measures peak, RMS, integrated loudness and headroom,
/// suggests the gain that brings the chosen reference to the target without pushing the peak
/// above the ceiling, reports it, and applies it.
public final class GainStaging: OfflineProcessor {
    public enum Reference: Int, Sendable { case loudness, rms, peak }

    private let reference: Reference
    private let target: Double
    private let ceiling: Double
    private var meter: LoudnessMeter?
    private var peak: Float = 0
    private var sumSquares = 0.0
    private var samples = 0
    private var gain: Float = 1
    private var measured: (peak: Double, rms: Double, lufs: Double, suggested: Double)?

    public init(_ p: EffectParameters) {
        reference = Reference(rawValue: p.int("reference")) ?? .loudness
        target = p.number("target", -18)
        ceiling = p.number("ceiling", -1)
    }

    public var needsAnalysisPass: Bool { true }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        let hours = Double(format.totalFrames) / format.sampleRate / 3600 + 0.01
        meter = LoudnessMeter(sampleRate: format.sampleRate, channelCount: max(format.channelCount, 1), dualMono: format.channelCount == 1, historyHours: hours)
        peak = 0
        sumSquares = 0
        samples = 0
        measured = nil
    }

    public func analyze(_ chunk: AudioChunk) throws {
        let n = chunk.frameCount
        for ch in chunk.channels {
            peak = max(peak, VectorOps.peak(ch.base, n))
            sumSquares += Double(VectorOps.sumOfSquares(ch.base, n))
            samples += n
        }
        meter?.process(chunk.channels.map(\.base), frameCount: n)
    }

    /// Computes the measurements and suggested gain (dB) from the analysis pass.
    private func conclude() {
        guard measured == nil else { return }
        let peakDB = Double(Decibels.fromLinear(peak))
        let rmsDB = samples > 0 ? Decibels.fromPower(sumSquares / Double(samples)) : -.infinity
        let lufs = meter?.integrated ?? -.infinity
        let level: Double
        switch reference {
        case .loudness: level = lufs
        case .rms: level = rmsDB
        case .peak: level = peakDB
        }
        var suggested = level.isFinite ? target - level : 0
        if peakDB.isFinite { suggested = min(suggested, ceiling - peakDB) }
        measured = (peakDB, rmsDB, lufs, suggested)
        gain = Float(Decibels.toLinear(suggested))
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        conclude()
        let g = gain
        output.appendFrames(count: chunk.frameCount) { c, dst in
            var gg = g
            vDSP_vsmul(chunk.channels[min(c, chunk.channels.count - 1)].base, 1, &gg, dst.base, 1, vDSP_Length(chunk.frameCount))
        }
    }

    public func report() -> AnalysisReport? {
        conclude()
        guard let m = measured else { return nil }
        func db(_ v: Double, _ unit: String) -> String { v.isFinite ? String(format: "%.1f %@", v, unit) : "−∞ \(unit)" }
        return AnalysisReport(title: "Volume Check", lines: [
            .init("Peak", db(m.peak, "dBFS")),
            .init("RMS", db(m.rms, "dBFS")),
            .init("Integrated loudness", db(m.lufs, "LUFS")),
            .init("Headroom", m.peak.isFinite ? String(format: "%.1f dB", -m.peak) : "—"),
            .init("Suggested gain", String(format: "%+.1f dB", m.suggested)),
        ])
    }
}
