import Accelerate
import Foundation

/// Auto Duck (Audacity's `AutoDuck.cpp`): lowers the selected audio wherever the control
/// track (`EffectContext.sidechain`) is above a threshold.
///
/// The analysis pass runs Audacity's detector over the control signal (100-sample RMS
/// window, "maximum pause" hysteresis) and collects duck regions widened by the outer
/// fades; the processing pass applies Audacity's dB-linear fades (outer + inner length)
/// clamped at the duck amount.
public final class AutoDuckProcessor: OfflineProcessor {
    static let rmsWindow = 100

    static let specs: [ParamSpec] = [
        ParamSpec("duckAmount", "Duck amount", .number(min: -24, max: 0, default: -12, unit: .decibels)),
        ParamSpec("maximumPause", "Maximum pause", .number(min: 0, max: 60, default: 1, unit: .seconds),
                  help: "Gaps in the control signal shorter than this do not release the duck."),
        ParamSpec("outerFadeDown", "Outer fade down length", .number(min: 0, max: 3, default: 0.5, unit: .seconds)),
        ParamSpec("outerFadeUp", "Outer fade up length", .number(min: 0, max: 3, default: 0.5, unit: .seconds)),
        ParamSpec("innerFadeDown", "Inner fade down length", .number(min: 0, max: 3, default: 0, unit: .seconds)),
        ParamSpec("innerFadeUp", "Inner fade up length", .number(min: 0, max: 3, default: 0, unit: .seconds)),
        ParamSpec("threshold", "Threshold", .number(min: -100, max: 0, default: -30, unit: .decibels),
                  help: "Control-track RMS level above which the audio is ducked."),
    ]

    /// A ducked span in frames relative to the selection start (may extend beyond it).
    public struct Region: Sendable, Hashable {
        public var start: Int64
        public var end: Int64
    }

    private let p: EffectParameters
    private var sidechain: (any SidechainReader)?
    private var sampleRate = 48_000.0
    private var totalFrames: Int64 = 0
    private var control: [Float] = []
    // Detector state.
    private var window = [Float](repeating: 0, count: AutoDuckProcessor.rmsWindow)
    private var windowPos = 0
    private var windowSum = 0.0
    private var inRegion = false
    private var regionStart: Int64 = 0
    private var pauseCount: Int64 = 0
    private var analyzed: Int64 = 0
    /// Duck regions found by the analysis pass.
    public private(set) var regions: [Region] = []
    private var finalized = false

    public init(parameters: EffectParameters) {
        p = parameters.normalized(for: AutoDuckProcessor.specs)
    }

    public var needsAnalysisPass: Bool { true }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        guard let sc = context.sidechain else { throw DynamicsKit.EffectError.missingSidechain }
        sidechain = sc
        sampleRate = format.sampleRate
        totalFrames = format.totalFrames
        for i in window.indices { window[i] = 0 }
        windowPos = 0
        windowSum = 0
        inRegion = false
        pauseCount = 0
        analyzed = 0
        regions = []
        finalized = false
    }

    private func frames(_ seconds: Double) -> Int64 { Int64((seconds * sampleRate).rounded()) }

    public func analyze(_ chunk: AudioChunk) throws {
        guard let sidechain, chunk.frameCount > 0 else { return }
        if control.count < chunk.frameCount { control = [Float](repeating: 0, count: chunk.frameCount) }
        control.withUnsafeMutableBufferPointer { buf in
            sidechain.read(frame: chunk.startFrame, into: UnsafeMutableBufferPointer(rebasing: buf[0..<chunk.frameCount]))
        }
        let threshold = Decibels.toLinear(p.number("threshold"))
        let thresholdSquared = threshold * threshold * Double(AutoDuckProcessor.rmsWindow)
        let minPause = max(frames(p.number("maximumPause")), 1)
        for i in 0..<chunk.frameCount {
            let x = control[i]
            let sq = x * x
            windowSum += Double(sq - window[windowPos])
            window[windowPos] = sq
            windowPos = (windowPos + 1) % AutoDuckProcessor.rmsWindow
            let index = chunk.startFrame + Int64(i)
            if windowSum > thresholdSquared {
                pauseCount = 0
                if !inRegion {
                    inRegion = true
                    regionStart = max(index - Int64(AutoDuckProcessor.rmsWindow) - 1, 0)
                }
            } else if inRegion {
                pauseCount += 1
                if pauseCount >= minPause {
                    addRegion(start: regionStart, end: index - pauseCount)
                    inRegion = false
                }
            }
        }
        analyzed = max(analyzed, chunk.startFrame + Int64(chunk.frameCount))
        // Periodically re-sum to cancel rounding drift.
        windowSum = Double(window.reduce(0, +))
    }

    private func addRegion(start: Int64, end: Int64) {
        let r = Region(start: start - frames(p.number("outerFadeDown")), end: end + frames(p.number("outerFadeUp")))
        if let last = regions.last, r.start <= last.end {
            regions[regions.count - 1].end = max(last.end, r.end)
        } else {
            regions.append(r)
        }
    }

    private func finalizeRegions() {
        finalized = true
        if inRegion {
            addRegion(start: regionStart, end: max(analyzed, totalFrames))
            inRegion = false
        }
    }

    /// Gain in dB at `frame` for the found regions.
    func gainDB(at frame: Int64) -> Double {
        let duck = p.number("duckAmount")
        let down = max(Double(frames(p.number("outerFadeDown") + p.number("innerFadeDown"))), 1)
        let up = max(Double(frames(p.number("outerFadeUp") + p.number("innerFadeUp"))), 1)
        var lo = 0, hi = regions.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if regions[mid].end < frame { lo = mid + 1 } else { hi = mid }
        }
        guard lo < regions.count, regions[lo].start <= frame else { return 0 }
        let r = regions[lo]
        let gDown = duck * Double(frame - r.start) / down
        let gUp = duck * Double(r.end - frame) / up
        return max(max(gDown, gUp), duck)
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        if !finalized { finalizeRegions() }
        let n = chunk.frameCount
        guard n > 0 else { return }
        var gains = [Float](repeating: 1, count: n)
        var any = false
        for i in 0..<n {
            let db = gainDB(at: chunk.startFrame + Int64(i))
            if db != 0 {
                gains[i] = Float(pow(10, db / 20))
                any = true
            }
        }
        DynamicsKit.appendCopy(chunk, into: &output) { _, buf, count in
            guard any else { return }
            gains.withBase { g in vDSP_vmul(buf, 1, g, 1, buf, 1, vDSP_Length(count)) }
        }
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.autoDuck",
        name: "Auto Duck",
        category: .volumeCompression,
        summary: "Lowers music whenever a control track (such as a voice-over) is speaking.",
        params: specs,
        factoryPresets: [
            EffectPreset("Voice-over (−12 dB)", numbers: ["duckAmount": -12, "maximumPause": 1, "outerFadeDown": 0.5, "outerFadeUp": 0.5, "innerFadeDown": 0, "innerFadeUp": 0, "threshold": -30]),
            EffectPreset("Podcast Music Bed (−18 dB)", numbers: ["duckAmount": -18, "maximumPause": 1.5, "outerFadeDown": 0.8, "outerFadeUp": 1.2, "innerFadeDown": 0.2, "innerFadeUp": 0.3, "threshold": -35]),
            EffectPreset("Radio DJ (−9 dB, fast)", numbers: ["duckAmount": -9, "maximumPause": 0.5, "outerFadeDown": 0.2, "outerFadeUp": 0.4, "innerFadeDown": 0, "innerFadeUp": 0, "threshold": -30]),
        ],
        needsSidechain: true,
        offline: { AutoDuckProcessor(parameters: $0) }
    )
}
