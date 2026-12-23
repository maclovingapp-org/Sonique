import Foundation

/// Noise Gate (Audacity's `noisegate.ny`): attenuates the signal by "Level reduction"
/// whenever it stays below the threshold.
///
/// The detector looks ahead by the attack time (the audio is delayed by it), so the gate
/// is fully open when a sound starts; it stays open for "Hold" after the level drops, then
/// closes over "Decay". Gain moves linearly in dB. With "Gate frequencies above" > 0 a
/// Linkwitz-Riley (24 dB/oct) crossover splits the signal and only the highs are gated.
/// Latency equals the attack time.
public final class NoiseGateProcessor: RealtimeProcessor, @unchecked Sendable {
    private enum P: Int { case mode, stereoLink, lowCut, gateFrequency, reduction, threshold, attack, hold, decay }

    static let maximumAttackMs = 1000.0

    static let specs: [ParamSpec] = [
        ParamSpec("mode", "Select Function", .choice(options: ["Gate", "Analyze Noise Level"], default: 0)),
        ParamSpec("stereoLink", "Stereo Linking", .choice(options: ["Link Stereo Tracks", "Don't Link Stereo"], default: 0)),
        ParamSpec("lowCut", "Apply Low-Cut filter", .choice(options: ["No", "10Hz 6dB/octave", "20Hz 6dB/octave"], default: 0)),
        ParamSpec("gateFrequency", "Gate frequencies above", .number(min: 0, max: 10, default: 0, unit: .none),
                  help: "kHz. 0 gates the full spectrum; otherwise only frequencies above this are gated."),
        ParamSpec("levelReduction", "Level reduction", .number(min: -100, max: 0, default: -24, unit: .decibels)),
        ParamSpec("threshold", "Gate threshold", .number(min: -96, max: -6, default: -48, unit: .decibels)),
        ParamSpec("attack", "Attack", .number(min: 1, max: maximumAttackMs, default: 10, unit: .milliseconds)),
        ParamSpec("hold", "Hold", .number(min: 0, max: 2000, default: 50, unit: .milliseconds)),
        ParamSpec("decay", "Decay", .number(min: 10, max: 4000, default: 100, unit: .milliseconds)),
    ]

    private let bank = AtomicParameterBank(count: NoiseGateProcessor.specs.count)
    private var sampleRate = 48_000.0
    private var channelCapacity = 0
    private var ringSize = 1
    private var ring: UnsafeMutablePointer<Float>?          // [channel][ringSize] delayed audio
    private var gainDB: UnsafeMutablePointer<Double>?       // [channel]
    private var holdLeft: UnsafeMutablePointer<Int>?        // [channel]
    private var filters: UnsafeMutablePointer<BiquadState>? // [channel][5]: lowcut, LP×2, HP×2
    private var writePos = 0
    private var designedFor = (-1.0, -1.0, -1.0)
    private var lowCut = BiquadCoefficients.identity
    private var lp = BiquadCoefficients.identity
    private var hp = BiquadCoefficients.identity

    public init(parameters: EffectParameters) {
        DynamicsKit.store(parameters, specs: NoiseGateProcessor.specs, into: bank)
    }

    deinit {
        ring?.deallocate(); gainDB?.deallocate(); holdLeft?.deallocate(); filters?.deallocate()
    }

    private func value(_ p: P) -> Double { bank.load(p.rawValue) }

    private var isGating: Bool { value(.mode) < 0.5 }

    public var latencyFrames: Int { isGating ? Int((value(.attack) / 1000 * sampleRate).rounded()) : 0 }

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        self.sampleRate = sampleRate
        ring?.deallocate(); gainDB?.deallocate(); holdLeft?.deallocate(); filters?.deallocate()
        channelCapacity = max(channelCount, 1)
        ringSize = RealFFT.nextPowerOfTwo(Int(NoiseGateProcessor.maximumAttackMs / 1000 * sampleRate) + 2)
        ring = DynamicsKit.allocateZeroed(Float.self, channelCapacity * ringSize)
        gainDB = DynamicsKit.allocateZeroed(Double.self, channelCapacity)
        holdLeft = DynamicsKit.allocateZeroed(Int.self, channelCapacity)
        let f = UnsafeMutablePointer<BiquadState>.allocate(capacity: channelCapacity * 5)
        f.initialize(repeating: BiquadState(), count: channelCapacity * 5)
        filters = f
        designedFor = (-1, -1, -1)
        reset()
    }

    public func setParameters(_ parameters: EffectParameters) {
        DynamicsKit.store(parameters, specs: NoiseGateProcessor.specs, into: bank)
    }

    public func reset() {
        ring?.update(repeating: 0, count: channelCapacity * ringSize)
        for c in 0..<channelCapacity {
            gainDB?[c] = value(.reduction)
            holdLeft?[c] = 0
        }
        if let filters { for i in 0..<(channelCapacity * 5) { filters[i].reset() } }
        writePos = 0
    }

    private func designFilters() {
        let key = (value(.lowCut), value(.gateFrequency), sampleRate)
        guard key != designedFor else { return }
        designedFor = key
        let cut = value(.lowCut) >= 1.5 ? 20.0 : 10.0
        lowCut = BiquadCoefficients.firstOrder(highPass: true, frequency: cut, sampleRate: sampleRate)
        let f = min(max(value(.gateFrequency) * 1000, 10), sampleRate * 0.45)
        lp = .design(.lowPass, frequency: f, sampleRate: sampleRate, q: 0.7071)
        hp = .design(.highPass, frequency: f, sampleRate: sampleRate, q: 0.7071)
    }

    public func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        guard let ring, let gainDB, let holdLeft, let filters else { return }
        let chans = min(channelCount, channelCapacity)
        guard chans > 0 else { return }
        designFilters()
        let applyLowCut = value(.lowCut) >= 0.5
        if applyLowCut {
            for c in 0..<chans { filters[c * 5].process(channels[c], count: frameCount, lowCut) }
        }
        guard isGating else { return }
        let reduction = min(value(.reduction), 0)
        let threshold = Float(Decibels.toLinear(value(.threshold)))
        let delay = min(latencyFrames, ringSize - 1)
        let holdSamples = Int(value(.hold) / 1000 * sampleRate)
        let openStep = -reduction / max(value(.attack) / 1000 * sampleRate, 1)
        let closeStep = -reduction / max(value(.decay) / 1000 * sampleRate, 1)
        let linked = value(.stereoLink) < 0.5
        let split = value(.gateFrequency) > 0
        let mask = ringSize - 1
        for i in 0..<frameCount {
            var linkedLevel: Float = 0
            if linked { for c in 0..<chans { linkedLevel = max(linkedLevel, abs(channels[c][i])) } }
            for c in 0..<chans {
                let x = channels[c][i]
                let level = linked ? linkedLevel : abs(x)
                // Linked channels share channel 0's gain state.
                let s = linked ? 0 : c
                if !linked || c == 0 {
                    if level > threshold {
                        holdLeft[s] = holdSamples + delay
                    }
                    if holdLeft[s] > 0 {
                        holdLeft[s] -= 1
                        gainDB[s] = min(0, gainDB[s] + openStep)
                    } else {
                        gainDB[s] = max(reduction, gainDB[s] - closeStep)
                    }
                }
                let base = ring + c * ringSize
                base[writePos] = x
                let delayed = base[(writePos - delay) & mask]
                let g = Float(pow(10, gainDB[s] / 20))
                if split {
                    let low = filters[c * 5 + 2].tick(filters[c * 5 + 1].tick(Double(delayed), lp), lp)
                    let high = filters[c * 5 + 4].tick(filters[c * 5 + 3].tick(Double(delayed), hp), hp)
                    channels[c][i] = Float(low) + Float(high) * g
                } else {
                    channels[c][i] = delayed * g
                }
            }
            writePos = (writePos + 1) & mask
        }
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.noiseGate",
        name: "Noise Gate",
        category: .noiseRepair,
        summary: "Turns the level down whenever the signal falls below a threshold.",
        params: specs,
        factoryPresets: [
            EffectPreset("Default", numbers: ["levelReduction": -24, "threshold": -48, "attack": 10, "hold": 50, "decay": 100]),
            EffectPreset("Voice (Tight)", numbers: ["levelReduction": -30, "threshold": -45, "attack": 5, "hold": 100, "decay": 200]),
            EffectPreset("Drums (Fast)", numbers: ["levelReduction": -40, "threshold": -35, "attack": 1, "hold": 20, "decay": 60]),
            EffectPreset("Hiss Only (above 4 kHz)", numbers: ["levelReduction": -18, "threshold": -50, "gateFrequency": 4, "attack": 10, "hold": 50, "decay": 150]),
        ],
        realtime: { NoiseGateProcessor(parameters: $0) },
        response: { p, _ in
            let n = p.normalized(for: specs)
            let t = n.number("threshold"), r = n.number("levelReduction")
            return DynamicsKit.transferCurve(range: -100...0, outputRange: -200...0) { $0 > t ? $0 : $0 + r }
        },
        offline: { p in
            let n = p.normalized(for: specs)
            return n.int("mode") == 1 ? NoiseGateAnalyzer() : DynamicsKit.RealtimeRenderer(NoiseGateProcessor(parameters: n))
        }
    )
}

/// "Analyze Noise Level": passes audio through and reports the peak of (up to) the first
/// 20 seconds with a suggested threshold 1 dB above it.
public final class NoiseGateAnalyzer: OfflineProcessor {
    private var sampleRate = 48_000.0
    private var peak: Float = 0

    public init() {}

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        sampleRate = format.sampleRate
        peak = 0
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        let limit = Int64(20 * sampleRate)
        if chunk.startFrame < limit {
            let n = Int(min(Int64(chunk.frameCount), limit - chunk.startFrame))
            for ch in chunk.channels { peak = max(peak, VectorOps.peak(ch.base, n)) }
        }
        output.append(chunk)
    }

    public func report() -> AnalysisReport? {
        let db = Double(Decibels.fromLinear(peak))
        let peakText = db.isFinite ? String(format: "%.1f dB", db) : "silence"
        let suggested = db.isFinite ? String(format: "%.1f dB", min(max(db + 1, -96), -6)) : "—"
        return AnalysisReport(title: "Noise Gate", lines: [
            AnalysisReport.Line("Peak based on first 20 seconds", peakText),
            AnalysisReport.Line("Suggested Threshold Setting", suggested),
        ])
    }
}
