import Foundation
import SoniqueDSP
import Synchronization

/// One metered channel, written by an audio thread and read by the UI at display rate.
///
/// The audio thread folds each block into a peak (atomic max), a smoothed RMS and a clip
/// counter. The UI reads with `take()`, which returns the peak since the previous read.
final class MeterChannel: @unchecked Sendable {
    private let peakBits = Atomic<UInt32>(0)
    private let rmsBits = Atomic<UInt32>(0)
    private let clipCount = Atomic<Int>(0)
    /// Audio-thread-only smoothing state.
    private var meanSquare: Float = 0

    /// RMS integration time constant (seconds).
    static let rmsTime: Float = 0.3

    /// Folds a block into the meter (audio thread).
    @inline(__always) func update(_ p: UnsafePointer<Float>, _ n: Int, sampleRate: Double) {
        guard n > 0 else { return }
        let peak = VectorOps.peak(p, n)
        let ms = VectorOps.sumOfSquares(p, n) / Float(n)
        let a = min(Float(n) / (MeterChannel.rmsTime * Float(sampleRate)), 1)
        meanSquare += (ms - meanSquare) * a
        if meanSquare < 1e-20 { meanSquare = 0 }
        rmsBits.store(meanSquare.squareRoot().bitPattern, ordering: .relaxed)
        var current = peakBits.load(ordering: .relaxed)
        while Float(bitPattern: current) < peak {
            let (exchanged, original) = peakBits.compareExchange(expected: current, desired: peak.bitPattern, ordering: .relaxed)
            if exchanged { break }
            current = original
        }
        if peak >= 1 { clipCount.add(1, ordering: .relaxed) }
    }

    /// Decays the RMS toward silence when nothing is rendered (audio thread).
    @inline(__always) func decay(frames n: Int, sampleRate: Double) {
        guard meanSquare > 0 else { return }
        let a = min(Float(n) / (MeterChannel.rmsTime * Float(sampleRate)), 1)
        meanSquare -= meanSquare * a
        if meanSquare < 1e-20 { meanSquare = 0 }
        rmsBits.store(meanSquare.squareRoot().bitPattern, ordering: .relaxed)
    }

    /// Peak since the last call, current RMS, and clip count (UI thread).
    func take() -> (peak: Float, rms: Float, clips: Int) {
        let p = Float(bitPattern: peakBits.exchange(0, ordering: .relaxed))
        let r = Float(bitPattern: rmsBits.load(ordering: .relaxed))
        return (p, r, clipCount.load(ordering: .relaxed))
    }

    func resetClips() { clipCount.store(0, ordering: .relaxed) }

    func resetAll() {
        peakBits.store(0, ordering: .relaxed)
        rmsBits.store(0, ordering: .relaxed)
        clipCount.store(0, ordering: .relaxed)
    }
}

/// A display-ready meter reading for one channel. Levels are in dBFS (`-.infinity` = silence).
public struct MeterReadout: Sendable, Hashable {
    public var peakDB: Double
    public var rmsDB: Double
    /// Peak-hold marker (holds for `MeterBallistics.holdTime`, then falls).
    public var holdDB: Double
    /// Number of clipped blocks since the indicator was last reset; stays lit until cleared.
    public var clipCount: Int
    public var isClipping: Bool { clipCount > 0 }

    public init(peakDB: Double = -.infinity, rmsDB: Double = -.infinity, holdDB: Double = -.infinity, clipCount: Int = 0) {
        self.peakDB = peakDB
        self.rmsDB = rmsDB
        self.holdDB = holdDB
        self.clipCount = clipCount
    }

    public static let silent = MeterReadout()
}

/// Peak-hold and fall-back ballistics applied on the reading side.
public struct MeterBallistics: Sendable, Hashable {
    /// Seconds a peak-hold marker stays before falling.
    public var holdTime: Double = 1.5
    /// dB per second the displayed peak falls.
    public var peakFallRate: Double = 24
    public init() {}
}

/// UI-side state that turns raw `MeterChannel` samples into readouts with hold and decay.
final class MeterDisplay {
    private var displayedPeak: Double = -.infinity
    private var hold: Double = -.infinity
    private var holdSetAt: Double = 0
    private var lastRead: Double = 0

    func read(_ channel: MeterChannel, now: Double, ballistics: MeterBallistics) -> MeterReadout {
        let (p, r, clips) = channel.take()
        let dt = lastRead == 0 ? 0 : max(now - lastRead, 0)
        lastRead = now
        let peakDB = Double(Decibels.fromLinear(p))
        let fallen = displayedPeak - ballistics.peakFallRate * dt
        displayedPeak = max(peakDB, fallen.isFinite ? fallen : -.infinity)
        if displayedPeak < -120 { displayedPeak = -.infinity }
        if peakDB >= hold || now - holdSetAt > ballistics.holdTime {
            hold = max(peakDB, displayedPeak)
            holdSetAt = now
        }
        return MeterReadout(peakDB: displayedPeak, rmsDB: Double(Decibels.fromLinear(r)), holdDB: hold, clipCount: clips)
    }

    func reset() {
        displayedPeak = -.infinity
        hold = -.infinity
    }
}

/// A group of meter channels (a track's stereo output, the master, device inputs).
final class MeterGroup: @unchecked Sendable {
    let channels: [MeterChannel]
    private let pointers: UnsafeMutablePointer<MeterChannel>

    init(count: Int) {
        channels = (0..<max(count, 1)).map { _ in MeterChannel() }
        pointers = .allocate(capacity: channels.count)
        for (i, c) in channels.enumerated() { (pointers + i).initialize(to: c) }
    }

    deinit {
        pointers.deinitialize(count: channels.count)
        pointers.deallocate()
    }

    var count: Int { channels.count }

    /// Audio-thread access without array bounds/ARC traffic on the array buffer.
    @inline(__always) func channel(_ i: Int) -> Unmanaged<MeterChannel> { Unmanaged.passUnretained(pointers[i]) }

    @inline(__always) func update(_ i: Int, _ p: UnsafePointer<Float>, _ n: Int, sampleRate: Double) {
        channel(i)._withUnsafeGuaranteedRef { $0.update(p, n, sampleRate: sampleRate) }
    }

    @inline(__always) func decay(frames n: Int, sampleRate: Double) {
        for i in RTRange(0, channels.count) { channel(i)._withUnsafeGuaranteedRef { $0.decay(frames: n, sampleRate: sampleRate) } }
    }

    func resetClips() { for c in channels { c.resetClips() } }
}
