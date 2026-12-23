import Foundation

/// Change Pitch: shifts pitch without changing duration (TimeStretcher + SincResampler).
///
/// The shift can be given in semitones + cents, as a percent change, or as a from → to
/// frequency or note; when the starting pitch is left at "detect" it is estimated from the
/// first two seconds of the selection with YIN (median of confident estimates).
public final class ChangePitch: OfflineProcessor {
    public enum Specify: Int, Sendable { case semitones, percent, frequency, note }

    private let parameters: EffectParameters
    private var format = AudioFormatInfo(sampleRate: 48_000, channelCount: 1, totalFrames: 0)
    private var stretcher: TimeStretcher?
    private var analysisMono: [Float] = []
    private var detected: Double?
    private var appliedRatio = 1.0

    public init(_ parameters: EffectParameters) {
        self.parameters = parameters
    }

    private var specify: Specify { Specify(rawValue: parameters.int("specify")) ?? .semitones }

    public var needsAnalysisPass: Bool {
        switch specify {
        case .frequency: parameters.number("fromHz") <= 0
        case .note: parameters.int("fromNote", -1) < 0
        case .semitones, .percent: false
        }
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        self.format = format
        stretcher = nil
        analysisMono.removeAll()
        detected = nil
    }

    public func analyze(_ chunk: AudioChunk) throws {
        let limit = Int(format.sampleRate * 2)
        guard analysisMono.count < limit else { return }
        let n = min(chunk.frameCount, limit - analysisMono.count)
        for i in 0..<n {
            var s: Float = 0
            for ch in chunk.channels { s += ch[i] }
            analysisMono.append(s / Float(max(chunk.channels.count, 1)))
        }
    }

    /// Median YIN estimate over the collected analysis audio.
    static func detectPitch(_ mono: [Float], sampleRate: Double) -> Double? {
        let window = 4096
        guard mono.count >= window else { return PitchDetector.detect(mono, sampleRate: sampleRate)?.frequency }
        var estimates = [Double]()
        var pos = 0
        mono.withUnsafeBufferPointer { buf in
            while pos + window <= mono.count {
                let slice = UnsafeBufferPointer(rebasing: buf[pos..<(pos + window)])
                if VectorOps.rms(slice.base, window) > 1e-4,
                   let e = PitchDetector.detect(slice, sampleRate: sampleRate), e.confidence > 0.8 {
                    estimates.append(e.frequency)
                }
                pos += window / 2
            }
        }
        guard !estimates.isEmpty else { return nil }
        return estimates.sorted()[estimates.count / 2]
    }

    /// Frequency multiplier implied by the parameters (and detected starting pitch).
    func pitchRatio() -> Double {
        let ratio: Double
        switch specify {
        case .semitones:
            ratio = Pitch.ratio(semitones: parameters.number("semitones") + parameters.number("cents") / 100)
        case .percent:
            ratio = 1 + parameters.number("percent") / 100
        case .frequency:
            let from = parameters.number("fromHz") > 0 ? parameters.number("fromHz") : (detected ?? 0)
            let to = parameters.number("toHz")
            ratio = from > 0 && to > 0 ? to / from : 1
        case .note:
            let fromNote = parameters.int("fromNote", -1)
            let from = fromNote >= 0 ? Pitch.frequency(midiNote: Double(fromNote)) : (detected ?? 0)
            let to = Pitch.frequency(midiNote: Double(parameters.int("toNote", 69)))
            ratio = from > 0 ? to / from : 1
        }
        return min(max(ratio, 0.01), 31)
    }

    private func makeStretcher() -> TimeStretcher {
        if needsAnalysisPass && detected == nil {
            detected = Self.detectPitch(analysisMono, sampleRate: format.sampleRate)
            analysisMono = []
        }
        let mode: TimeStretcher.Mode = parameters.bool("highQuality") ? .music : .speech
        let s = TimeStretcher(channelCount: format.channelCount, sampleRate: format.sampleRate, mode: mode)
        appliedRatio = pitchRatio()
        s.pitchRatio = appliedRatio
        stretcher = s
        return s
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        (stretcher ?? makeStretcher()).process(chunk, into: &output)
    }

    public func finish(into output: inout AudioOutput) throws {
        (stretcher ?? makeStretcher()).finish(into: &output)
    }

    public func report() -> AnalysisReport? {
        var lines: [AnalysisReport.Line] = []
        if let detected { lines.append(.init("Detected starting pitch", String(format: "%.2f Hz (%@)", detected, Pitch.name(frequency: detected)))) }
        lines.append(.init("Pitch change", String(format: "%+.2f semitones (%+.2f %%)", Pitch.semitones(ratio: appliedRatio), (appliedRatio - 1) * 100)))
        return AnalysisReport(title: "Change Pitch", lines: lines)
    }
}

/// Change Tempo: changes duration without changing pitch.
public final class ChangeTempo: OfflineProcessor {
    public enum Specify: Int, Sendable { case percent, bpm, length }

    private let parameters: EffectParameters
    private var stretcher: TimeStretcher?

    public init(_ parameters: EffectParameters) {
        self.parameters = parameters
    }

    /// Output duration ÷ input duration for a selection of `seconds`.
    func timeRatio(selectionSeconds seconds: Double) -> Double {
        let ratio: Double
        switch Specify(rawValue: parameters.int("specify")) ?? .percent {
        case .percent:
            ratio = 100 / (100 + parameters.number("percent"))
        case .bpm:
            let from = parameters.number("fromBPM"), to = parameters.number("toBPM")
            ratio = from > 0 && to > 0 ? from / to : 1
        case .length:
            let to = parameters.number("toLength")
            ratio = to > 0 && seconds > 0 ? to / seconds : 1
        }
        return min(max(ratio, 1.0 / 31), 20)
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        let mode: TimeStretcher.Mode = parameters.bool("highQuality") ? .music : .speech
        let s = TimeStretcher(channelCount: format.channelCount, sampleRate: format.sampleRate, mode: mode)
        s.timeRatio = timeRatio(selectionSeconds: Double(format.totalFrames) / format.sampleRate)
        stretcher = s
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        stretcher?.process(chunk, into: &output)
    }

    public func finish(into output: inout AudioOutput) throws {
        stretcher?.finish(into: &output)
    }
}
