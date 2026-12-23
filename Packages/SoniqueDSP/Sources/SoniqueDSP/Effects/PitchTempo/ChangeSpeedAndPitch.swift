import Foundation

/// Change Speed and Pitch: tape-style resampling (both pitch and duration change) with the
/// high-quality Kaiser-windowed `SincResampler`. Output length is exactly `round(n / speed)`.
public final class ChangeSpeedAndPitch: OfflineProcessor {
    public enum Specify: Int, Sendable { case percent, multiplier, vinyl, length }

    /// Vinyl speeds offered by the from/to RPM menus ("n/a" disables vinyl mode).
    public static let vinylSpeeds = ["33⅓", "45", "78", "n/a"]
    static let vinylRPM: [Double?] = [100.0 / 3, 45, 78, nil]

    private let parameters: EffectParameters
    private var resamplers: [SincResampler] = []
    private var gate = CreativeKit.OutputGate(channelCount: 1)
    private var speed = 1.0
    private var framesIn = 0
    private var scratch: [Float] = []

    public init(_ parameters: EffectParameters) {
        self.parameters = parameters
    }

    /// Playback speed multiplier (2 = twice as fast, an octave up, half the length).
    func speedMultiplier(selectionSeconds seconds: Double) -> Double {
        let s: Double
        switch Specify(rawValue: parameters.int("specify")) ?? .percent {
        case .percent:
            s = 1 + parameters.number("percent") / 100
        case .multiplier:
            s = parameters.number("multiplier", 1)
        case .vinyl:
            let from = Self.vinylRPM[min(max(parameters.int("fromRPM"), 0), 3)]
            let to = Self.vinylRPM[min(max(parameters.int("toRPM"), 0), 3)]
            s = from.flatMap { f in to.map { $0 / f } } ?? 1
        case .length:
            let to = parameters.number("toLength")
            s = to > 0 && seconds > 0 ? seconds / to : 1
        }
        return min(max(s, 0.01), 50)
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        speed = speedMultiplier(selectionSeconds: Double(format.totalFrames) / format.sampleRate)
        resamplers = (0..<format.channelCount).map { _ in SincResampler(ratio: 1 / speed, quality: .high) }
        gate = CreativeKit.OutputGate(channelCount: format.channelCount)
        framesIn = 0
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        framesIn += chunk.frameCount
        for (c, r) in resamplers.enumerated() {
            scratch.removeAll(keepingCapacity: true)
            r.process(UnsafeBufferPointer(start: chunk.channels[min(c, chunk.channels.count - 1)].base, count: chunk.frameCount), output: &scratch)
            gate.push(channel: c, scratch)
        }
        gate.emit(limit: Int((Double(framesIn) / speed).rounded(.down)), into: &output)
    }

    public func finish(into output: inout AudioOutput) throws {
        for (c, r) in resamplers.enumerated() {
            scratch.removeAll(keepingCapacity: true)
            r.flush(output: &scratch)
            gate.push(channel: c, scratch)
        }
        gate.finish(length: Int((Double(framesIn) / speed).rounded()), into: &output)
    }
}

/// Sliding Stretch: tempo and pitch that glide linearly from initial to final values across
/// the selection (phase vocoder, retuned every 1024 input frames).
public final class SlidingStretch: OfflineProcessor {
    private let parameters: EffectParameters
    private var stretcher: TimeStretcher?
    private var totalFrames: Int64 = 1
    private static let block = 1024

    public init(_ parameters: EffectParameters) {
        self.parameters = parameters
    }

    private var usesPercentPitch: Bool { parameters.int("pitchUnit") == 1 }

    /// Tempo multiplier and pitch ratio at relative position `t` ∈ 0…1.
    func ratios(at t: Double) -> (tempo: Double, pitch: Double) {
        let tempoPct = parameters.number("tempoStart") + (parameters.number("tempoEnd") - parameters.number("tempoStart")) * t
        let pitch: Double
        if usesPercentPitch {
            let p = parameters.number("pitchStartPercent") + (parameters.number("pitchEndPercent") - parameters.number("pitchStartPercent")) * t
            pitch = 1 + p / 100
        } else {
            let st = parameters.number("pitchStart") + (parameters.number("pitchEnd") - parameters.number("pitchStart")) * t
            pitch = Pitch.ratio(semitones: st)
        }
        return (max(1 + tempoPct / 100, 0.05), min(max(pitch, 0.05), 20))
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        totalFrames = max(format.totalFrames, 1)
        let s = TimeStretcher(channelCount: format.channelCount, sampleRate: format.sampleRate, mode: .music)
        s.allowsIdentityBypass = false
        let start = ratios(at: 0), end = ratios(at: 1)
        s.minimumResampleRatio = 1 / max(start.pitch, end.pitch)
        s.timeRatio = 1 / start.tempo
        s.pitchRatio = start.pitch
        stretcher = s
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        guard let stretcher else { return }
        var pos = 0
        while pos < chunk.frameCount {
            let n = min(Self.block, chunk.frameCount - pos)
            let t = (Double(chunk.startFrame) + Double(pos) + Double(n) / 2) / Double(totalFrames)
            let r = ratios(at: min(max(t, 0), 1))
            stretcher.timeRatio = 1 / r.tempo
            stretcher.pitchRatio = r.pitch
            let sub = chunk.channels.map { UnsafeBufferPointer(start: $0.base + pos, count: n) }
            stretcher.process(AudioChunk(channels: sub, frameCount: n, startFrame: chunk.startFrame + Int64(pos)), into: &output)
            pos += n
        }
    }

    public func finish(into output: inout AudioOutput) throws {
        stretcher?.finish(into: &output)
    }
}
