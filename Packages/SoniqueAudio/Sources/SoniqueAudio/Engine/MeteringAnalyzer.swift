import Foundation
import SoniqueDSP
import Synchronization

/// Loudness and stereo analysis of the master output for the analysis panels.
public struct LoudnessReadout: Sendable, Hashable {
    /// LUFS over the last 400 ms.
    public var momentary: Double
    /// LUFS over the last 3 s.
    public var shortTerm: Double
    /// Gated integrated LUFS since the last reset.
    public var integrated: Double
    /// Loudness range (LU).
    public var range: Double
    /// Maximum true peak since the last reset (dBTP).
    public var truePeakDB: Double
    /// Phase correlation −1 (out of phase) … +1 (mono), ~300 ms window.
    public var correlation: Double

    public init(momentary: Double = -.infinity, shortTerm: Double = -.infinity, integrated: Double = -.infinity, range: Double = 0, truePeakDB: Double = -.infinity, correlation: Double = 0) {
        self.momentary = momentary
        self.shortTerm = shortTerm
        self.integrated = integrated
        self.range = range
        self.truePeakDB = truePeakDB
        self.correlation = correlation
    }

    public static let silent = LoudnessReadout()
}

/// Runs on its own thread while audio is flowing: reads the output callback's metering ring
/// and computes EBU R128 loudness (`LoudnessMeter`), true peak, phase correlation and
/// vectorscope points. Values are published through atomics; the thread exits when stopped
/// so an idle engine has no wakeups.
final class MeteringAnalyzer: @unchecked Sendable {
    private let ring: SPSCRingBuffer
    private let sampleRate: Double
    private let running = AtomicFlag()
    private let resetRequested = AtomicFlag()
    private let finished = Mutex<DispatchSemaphore?>(nil)
    private let values = (0..<6).map { _ in AtomicDouble(-.infinity) }
    private let scope = Mutex<[SIMD2<Float>]>([])
    /// The last `windowFrames` frames of the output, left and right, for the live spectrum (P-41).
    private let window = Mutex<[[Float]]>([[], []])
    static let scopePoints = 1_024
    static let windowFrames = 4_096

    init(ring: SPSCRingBuffer, sampleRate: Double) {
        self.ring = ring
        self.sampleRate = sampleRate
        values[3].store(0)
        values[5].store(0)
    }

    var isRunning: Bool { running.load() }

    func start() {
        guard !running.load() else { return }
        running.store(true)
        let done = DispatchSemaphore(value: 0)
        finished.withLock { $0 = done }
        let thread = Thread { [self] in
            run()
            done.signal()
        }
        thread.name = "Sonique Metering"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func stop() {
        guard running.load() else { return }
        running.store(false)
        let done = finished.withLock { s -> DispatchSemaphore? in
            let d = s
            s = nil
            return d
        }
        done?.wait()
    }

    func reset() { resetRequested.store(true) }

    var readout: LoudnessReadout {
        LoudnessReadout(momentary: values[0].load(), shortTerm: values[1].load(), integrated: values[2].load(), range: values[3].load(), truePeakDB: values[4].load(), correlation: values[5].load())
    }

    func vectorscope() -> [SIMD2<Float>] { scope.withLock { $0 } }

    /// The most recent output frames (what is heard), left and right.
    func outputWindow() -> [[Float]] { window.withLock { $0 } }

    private func run() {
        let meter = LoudnessMeter(sampleRate: sampleRate, channelCount: 2, historyHours: 6)
        let chunk = 4_800
        var interleaved = [Float](repeating: 0, count: chunk * 2)
        var left = [Float](repeating: 0, count: chunk), right = left
        var sLR = 0.0, sLL = 0.0, sRR = 0.0
        let tau = 0.3 * sampleRate
        var points = [SIMD2<Float>]()
        points.reserveCapacity(MeteringAnalyzer.scopePoints)
        let w = MeteringAnalyzer.windowFrames
        var winL = [Float](), winR = [Float]()
        winL.reserveCapacity(2 * w)
        winR.reserveCapacity(2 * w)
        while running.load() {
            if resetRequested.take() {
                meter.reset()
                sLR = 0
                sLL = 0
                sRR = 0
            }
            let frames = min(ring.availableToRead / 2, chunk)
            if frames == 0 {
                Thread.sleep(forTimeInterval: 0.02)
                continue
            }
            interleaved.withMutableBase { _ = ring.read(into: $0, count: frames * 2) }
            var lr = 0.0, ll = 0.0, rr = 0.0
            for i in 0..<frames {
                let l = interleaved[2 * i], r = interleaved[2 * i + 1]
                left[i] = l
                right[i] = r
                lr += Double(l * r)
                ll += Double(l * l)
                rr += Double(r * r)
            }
            let a = min(Double(frames) / tau, 1)
            sLR += (lr / Double(frames) - sLR) * a
            sLL += (ll / Double(frames) - sLL) * a
            sRR += (rr / Double(frames) - sRR) * a
            left.withBase { l in right.withBase { r in meter.process([l, r], frameCount: frames) } }
            values[0].store(meter.momentary)
            values[1].store(meter.shortTerm)
            values[2].store(meter.integrated)
            values[3].store(meter.loudnessRange)
            values[4].store(meter.truePeakDB)
            let denominator = (sLL * sRR).squareRoot()
            values[5].store(denominator > 1e-12 ? min(max(sLR / denominator, -1), 1) : 0)
            points.removeAll(keepingCapacity: true)
            let stride = max(frames / MeteringAnalyzer.scopePoints, 1)
            for i in Swift.stride(from: 0, to: frames, by: stride) { points.append(SIMD2(left[i], right[i])) }
            let snapshot = points
            scope.withLock { $0 = snapshot }
            winL.append(contentsOf: left[0..<frames])
            winR.append(contentsOf: right[0..<frames])
            if winL.count > w {
                winL.removeFirst(winL.count - w)
                winR.removeFirst(winR.count - w)
            }
            let l = winL, r = winR
            window.withLock { $0 = [l, r] }
        }
    }
}
