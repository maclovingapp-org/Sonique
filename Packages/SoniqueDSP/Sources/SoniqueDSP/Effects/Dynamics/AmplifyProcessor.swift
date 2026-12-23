import Accelerate
import Foundation

/// Amplify, real-time form: a smoothed gain of "Amplification (dB)".
///
/// The destructive form (`AmplifyOfflineProcessor`) additionally supports Audacity's
/// "New Peak Amplitude" mode and the "Allow clipping" guard, which need the selection's
/// peak; the real-time rack has no look-ahead over the whole selection so it uses the
/// amplification value only.
public final class AmplifyProcessor: RealtimeProcessor, @unchecked Sendable {
    static let specs: [ParamSpec] = [
        ParamSpec("mode", "Adjust by", .choice(options: ["Amplification", "New Peak Amplitude"], default: 1),
                  help: "Apply a fixed gain, or scale so the selection's peak lands on the new peak amplitude."),
        ParamSpec("amplification", "Amplification", .number(min: -50, max: 50, default: 0, unit: .decibels)),
        ParamSpec("newPeak", "New Peak Amplitude", .number(min: -50, max: 50, default: 0, unit: .decibels)),
        ParamSpec("allowClipping", "Allow clipping", .toggle(default: false),
                  help: "When off, the gain is reduced so the new peak never exceeds 0 dBFS."),
    ]

    private let bank = AtomicParameterBank(count: AmplifyProcessor.specs.count)
    private var current: Float = 1

    public init(parameters: EffectParameters) {
        DynamicsKit.store(parameters, specs: AmplifyProcessor.specs, into: bank)
        current = target
    }

    private var target: Float { Float(Decibels.toLinear(bank.load(1))) }

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) { current = target }

    public func setParameters(_ parameters: EffectParameters) {
        DynamicsKit.store(parameters, specs: AmplifyProcessor.specs, into: bank)
    }

    public func reset() { current = target }

    public func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        let g = target
        for c in 0..<channelCount {
            if g != current {
                VectorOps.rampMultiply(channels[c], channels[c], frameCount, from: current, to: g)
            } else if g != 1 {
                VectorOps.scale(channels[c], frameCount, by: g)
            }
        }
        current = g
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.amplify",
        name: "Adjust Volume",
        category: .volumeCompression,
        summary: "Changes the volume by a fixed amount or to a new peak level.",
        params: specs,
        factoryPresets: [
            EffectPreset("Peak to 0 dB", numbers: ["mode": 1, "newPeak": 0, "allowClipping": 0]),
            EffectPreset("Peak to −1 dB", numbers: ["mode": 1, "newPeak": -1, "allowClipping": 0]),
            EffectPreset("Half Volume (−6 dB)", numbers: ["mode": 0, "amplification": -6.0206, "allowClipping": 1]),
            EffectPreset("Double Volume (+6 dB)", numbers: ["mode": 0, "amplification": 6.0206, "allowClipping": 0]),
        ],
        realtime: { AmplifyProcessor(parameters: $0) },
        response: { p, _ in
            let n = p.normalized(for: specs)
            let gain = n.int("mode") == 0 ? n.number("amplification") : 0
            return DynamicsKit.transferCurve(range: -60...0, outputRange: -60...12) { $0 + gain }
        },
        offline: { AmplifyOfflineProcessor(parameters: $0) }
    )
}

/// Amplify as a destructive effect: measures the selection's peak in an analysis pass so it
/// can apply "New Peak Amplitude" and refuse to clip unless "Allow clipping" is on.
public final class AmplifyOfflineProcessor: OfflineProcessor {
    private let parameters: EffectParameters
    private var peak: Float = 0
    private var gain: Float = 1
    private var resolved = false

    public init(parameters: EffectParameters) {
        self.parameters = parameters.normalized(for: AmplifyProcessor.specs)
    }

    public var needsAnalysisPass: Bool { true }

    /// Gain in dB that will be applied, available after the analysis pass.
    public private(set) var appliedGainDB: Double = 0

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        peak = 0
        resolved = false
    }

    public func analyze(_ chunk: AudioChunk) throws {
        for ch in chunk.channels { peak = max(peak, VectorOps.peak(ch.base, chunk.frameCount)) }
    }

    /// Gain (dB) for a measured peak.
    static func gainDB(_ p: EffectParameters, peak: Float) -> Double {
        let peakDB = peak > 0 ? Double(Decibels.fromLinear(peak)) : -.infinity
        var g = p.int("mode") == 1 ? (peakDB.isFinite ? p.number("newPeak") - peakDB : 0) : p.number("amplification")
        if !p.bool("allowClipping"), peakDB.isFinite, peakDB + g > 0 { g = -peakDB }
        return g
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        if !resolved {
            appliedGainDB = AmplifyOfflineProcessor.gainDB(parameters, peak: peak)
            gain = Float(pow(10, appliedGainDB / 20))
            resolved = true
        }
        let g = gain
        DynamicsKit.appendCopy(chunk, into: &output) { _, buf, n in
            if g != 1 { VectorOps.scale(buf, n, by: g) }
        }
    }
}
