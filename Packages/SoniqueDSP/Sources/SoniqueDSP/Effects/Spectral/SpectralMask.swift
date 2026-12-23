import Accelerate
import Foundation

/// A time–frequency rectangle to attenuate (or boost), with soft edges.
///
/// Frames are relative to the start of the processed audio. `feather` is the width of the
/// soft edge as a fraction of the region's duration and bandwidth (0 = hard edges, 0.5 = the
/// ramps meet in the middle); ramps lie inside the region so nothing outside it changes
/// beyond the STFT's own time/frequency resolution.
public struct SpectralRegion: Sendable, Hashable, Codable {
    public var startFrame: Int64
    public var endFrame: Int64
    public var lowHz: Double
    public var highHz: Double
    /// Gain at the region's core, dB (negative attenuates).
    public var gainDB: Double
    public var feather: Double

    public init(startFrame: Int64, endFrame: Int64, lowHz: Double, highHz: Double, gainDB: Double = -30, feather: Double = 0.15) {
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.lowHz = lowHz
        self.highHz = highHz
        self.gainDB = gainDB
        self.feather = feather
    }

    /// Soft-edge weight 0…1 of `x` within `lo…hi` (raised-cosine ramps of width `feather·(hi−lo)`).
    @inline(__always)
    static func weight(_ x: Double, _ lo: Double, _ hi: Double, feather: Double) -> Double {
        guard x >= lo, x <= hi, hi > lo else { return 0 }
        let ramp = min(max(feather, 0), 0.5) * (hi - lo)
        guard ramp > 0 else { return 1 }
        let edge = min(x - lo, hi - x) / ramp
        guard edge < 1 else { return 1 }
        return 0.5 - 0.5 * cos(Double.pi * edge)
    }
}

/// Non-destructive spectral mask renderer used by the clip-level Spectral Brush: an STFT
/// (2048-point Hann at 48 kHz, 75 % overlap) whose bins are scaled by the summed dB gains of
/// every region covering them. Output length equals input length.
public final class SpectralMaskProcessor: OfflineProcessor {
    public let regions: [SpectralRegion]
    private var stft: STFTProcessor?
    private var gains: [Float] = []
    private var gainDB: [Double] = []

    public init(regions: [SpectralRegion]) {
        self.regions = regions.filter { $0.endFrame > $0.startFrame && $0.highHz > $0.lowHz }
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        let size = RealFFT.nextPowerOfTwo(max(Int(format.sampleRate / 24), 256))
        stft = STFTProcessor(fftSize: size, overlap: 4, channelCount: max(format.channelCount, 1), sampleRate: format.sampleRate)
        gains = [Float](repeating: 1, count: size / 2 + 1)
        gainDB = [Double](repeating: 0, count: size / 2 + 1)
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        if regions.isEmpty {
            output.append(chunk)
            return
        }
        stft?.process(chunk, into: &output) { self.apply($0) }
    }

    public func finish(into output: inout AudioOutput) throws {
        guard !regions.isEmpty else { return }
        stft?.finish(into: &output) { self.apply($0) }
    }

    private func apply(_ frame: SpectralFrame) {
        let t = Double(frame.centerFrame)
        var active = false
        for k in gainDB.indices { gainDB[k] = 0 }
        for r in regions {
            let wt = SpectralRegion.weight(t, Double(r.startFrame), Double(r.endFrame), feather: r.feather)
            guard wt > 0 else { continue }
            active = true
            let lo = frame.bin(forFrequency: r.lowHz), hi = frame.bin(forFrequency: r.highHz)
            guard hi >= lo else { continue }
            for k in lo...hi {
                let wf = SpectralRegion.weight(frame.frequency(ofBin: k), r.lowHz, r.highHz, feather: r.feather)
                gainDB[k] += r.gainDB * wt * wf
            }
        }
        guard active else { return }
        for k in gains.indices { gains[k] = Float(Decibels.toLinear(max(gainDB[k], -200))) }
        gains.withBase { g in for c in 0..<frame.real.count { frame.applyGains(channel: c, g) } }
    }
}

/// Spectral Delete: removes everything inside the spectral selection (all bins whose centre
/// lies within the selected band are zeroed for the whole time selection).
public final class SpectralDelete: OfflineProcessor {
    private var stft: STFTProcessor?
    private var range: ClosedRange<Double>?
    private var gains: [Float] = []

    public init() {}

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        range = context.spectralRange
        let size = RealFFT.nextPowerOfTwo(max(Int(format.sampleRate / 12), 256))
        let s = STFTProcessor(fftSize: size, overlap: 4, channelCount: max(format.channelCount, 1), sampleRate: format.sampleRate)
        gains = (0..<(size / 2 + 1)).map { k in
            guard let range else { return 1 }
            return range.contains(s.frame.frequency(ofBin: k)) ? 0 : 1
        }
        stft = s
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        guard range != nil, let stft else {
            output.append(chunk)
            return
        }
        stft.process(chunk, into: &output) { self.apply($0) }
    }

    public func finish(into output: inout AudioOutput) throws {
        guard range != nil, let stft else { return }
        stft.finish(into: &output) { self.apply($0) }
    }

    private func apply(_ frame: SpectralFrame) {
        gains.withBase { g in for c in 0..<frame.real.count { frame.applyGains(channel: c, g) } }
    }
}
