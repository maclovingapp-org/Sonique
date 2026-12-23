import Foundation
import SoniqueCore
import SoniqueDSP

// Plain-old-data structures read by the audio thread. They contain only numbers, raw
// pointers into the snapshot arena / mmapped sample blocks, and `unowned(unsafe)` object
// references, so copying or reading them never touches reference counts.

/// One channel of clip audio as a list of spans over mmapped blocks.
struct SpanList {
    /// `count + 1` source-sample offsets; span `i` covers `[starts[i], starts[i+1])`.
    var starts: UnsafeMutablePointer<Int64>
    /// First sample of each span, or nil for digital silence.
    var samples: UnsafeMutablePointer<UnsafePointer<Float>?>
    /// Index into `RenderSnapshot.blocks` (prefetching), -1 for silence.
    var blockIndex: UnsafeMutablePointer<Int32>
    /// Offset of each span inside its block (prefetching).
    var blockOffset: UnsafeMutablePointer<Int32>
    var count: Int
    var length: Int64

    /// Index of the span containing source sample `s` (requires 0 ≤ s < length).
    @inline(__always) func span(containing s: Int64) -> Int {
        var lo = 0, hi = count
        while hi - lo > 1 {
            let mid = (lo + hi) >> 1
            if starts[mid] <= s { lo = mid } else { hi = mid }
        }
        return lo
    }
}

/// Allocation-free replica of `Envelope.value(at:)` over arena arrays.
struct EnvelopeTable {
    var times: UnsafeMutablePointer<Double>
    var values: UnsafeMutablePointer<Double>
    var curves: UnsafeMutablePointer<Double>
    var count: Int
    var defaultValue: Double
    var logarithmic: Bool

    /// Same arithmetic, in the same order, as `Envelope.value(at:)` so results are bit-identical.
    @inline(__always) func value(at t: Double) -> Double {
        guard count > 0 else { return defaultValue }
        if t <= times[0] { return values[0] }
        if t >= times[count - 1] { return values[count - 1] }
        var lo = 0, hi = count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if times[mid] <= t { lo = mid } else { hi = mid }
        }
        let span = times[hi] - times[lo]
        var f = span > 0 ? (t - times[lo]) / span : 1
        let curve = curves[hi]
        if curve != 0 { f = pow(f, pow(4, -curve)) }
        if logarithmic {
            let la = log(max(values[lo], 1e-6)), lb = log(max(values[hi], 1e-6))
            return exp(la + (lb - la) * f)
        }
        return values[lo] + (values[hi] - values[lo]) * f
    }

    static func make(_ e: Envelope, arena: SnapshotArena) -> EnvelopeTable {
        EnvelopeTable(
            times: arena.copy(e.points.map(\.time)),
            values: arena.copy(e.points.map(\.value)),
            curves: arena.copy(e.points.map(\.curve)),
            count: e.points.count,
            defaultValue: e.defaultValue,
            logarithmic: e.interpolation == .logarithmic)
    }
}

/// Static gain × envelope × fades of a clip, evaluated exactly like `Clip.gain(at:)`.
struct ClipGain {
    var staticGain: Double
    var envelope: EnvelopeTable
    var start: Double
    var end: Double
    var sourceStart: Double
    var fadeInLength: Double
    var fadeInShape: FadeShape
    var fadeOutLength: Double
    var fadeOutShape: FadeShape

    @inline(__always) func value(at t: Double) -> Double {
        var g = staticGain
        g *= envelope.value(at: t - sourceStart)
        if fadeInLength > 0, t < start + fadeInLength {
            g *= fadeInShape.gain((t - start) / fadeInLength)
        }
        if fadeOutLength > 0, t > end - fadeOutLength {
            g *= fadeOutShape.gain((end - t) / fadeOutLength)
        }
        return g
    }

    /// True when every sample in `[t0, t1]` has the same gain (no envelope points, outside fades).
    @inline(__always) func isConstant(from t0: Double, to t1: Double) -> Bool {
        if envelope.count > 0 { return false }
        if fadeInLength > 0, t0 < start + fadeInLength { return false }
        if fadeOutLength > 0, t1 > end - fadeOutLength { return false }
        return true
    }

    var constantValue: Double { staticGain * envelope.defaultValue }
}

/// A clip as the mixer reads it.
struct ClipRender {
    /// Timeline sample of the first visible sample.
    var timelineStart: Int64
    /// Source index = timelineSample − timelineStart + sourceOffset.
    var sourceOffset: Int64
    var channels: UnsafeMutablePointer<SpanList>
    var channelCount: Int
    var gain: ClipGain
}

/// Equal-power crossfade ramp applied over part of a region.
struct CrossfadeRamp {
    enum Kind: UInt8 { case none = 0, fadeIn = 1, fadeOut = 2 }
    var kind: Kind
    var start: Int64
    var end: Int64

    static let none = CrossfadeRamp(kind: .none, start: 0, end: 0)

    @inline(__always) func gain(at n: Int64) -> Double {
        switch kind {
        case .none: return 1
        case .fadeIn, .fadeOut:
            let len = Double(end - start)
            let x = len > 0 ? min(max(Double(n - start) / len, 0), 1) : 1
            return kind == .fadeIn ? sin(x * Double.pi / 2) : cos(x * Double.pi / 2)
        }
    }
}

/// A timeline interval where one clip is audible (after overlap resolution).
struct RenderRegion {
    var start: Int64
    var end: Int64
    var clip: Int
    var rampA: CrossfadeRamp
    var rampB: CrossfadeRamp
    var hasRamps: Bool { rampA.kind != .none || rampB.kind != .none }
}

/// A real-time effect in a rack.
struct EffectSlot {
    unowned(unsafe) var processor: any RealtimeProcessor
    /// Delays the dry path by `latency` when `wet` < 1 (nil when not needed).
    unowned(unsafe) var dryDelay: ChannelDelay?
    var wet: Float
    var latency: Int
}

/// One audio track as the mixer reads it.
struct TrackRender {
    var channelCount: Int
    var clips: UnsafeMutablePointer<ClipRender>
    var clipCount: Int
    var regions: UnsafeMutablePointer<RenderRegion>
    /// Running maximum of `regions[0...i].end`, for binary searching the first live region.
    var regionMaxEnd: UnsafeMutablePointer<Int64>
    var regionCount: Int
    var audible: Bool
    /// Per track channel: gain × pan/fold into the stereo bus.
    var gainL: UnsafeMutablePointer<Float>
    var gainR: UnsafeMutablePointer<Float>
    var effects: UnsafeMutablePointer<EffectSlot>
    var effectCount: Int
    /// Plugin-delay-compensation delay appended after the chain.
    var compensationDelay: Int
    unowned(unsafe) var compensation: ChannelDelay?
    /// Device input channel feeding each track channel while monitoring (-1 = none).
    var monitorInputs: UnsafeMutablePointer<Int32>
    var isMonitoring: Bool
    unowned(unsafe) var runtime: TrackRuntime
}

/// The whole mix as the audio thread sees it. Immutable once published.
struct SnapshotRT {
    var sampleRate: Double
    var tracks: UnsafeMutablePointer<TrackRender>
    var trackCount: Int
    var masterEffects: UnsafeMutablePointer<EffectSlot>
    var masterEffectCount: Int
    var masterGain: Float
    unowned(unsafe) var masterRuntime: TrackRuntime
    /// Largest track chain latency + master chain latency (frames).
    var totalLatency: Int
    /// End of the last clip plus the bounded effect decay allowance (timeline samples).
    var projectEnd: Int64
    var hasTimeTrack: Bool
    /// Time track speed envelope (percent of normal speed; timeline seconds).
    var timeTrack: EnvelopeTable
    var secondsPerBeat: Double
    var beatsPerBar: Int

    /// Playback speed factor at timeline sample `n` from the time track (1 when absent).
    @inline(__always) func timeTrackSpeed(at n: Double) -> Double {
        guard hasTimeTrack else { return 1 }
        return min(max(timeTrack.value(at: n / sampleRate) / 100, 0.01), 10)
    }
}
