import Foundation
import SoniqueCore

/// Where a clip's displayed audio comes from and how its samples map to the timeline.
///
/// If the clip has a valid render cache (stretch, speed, pitch, mask or rate conversion already
/// rendered at the project rate), the cache is drawn; otherwise the raw source is drawn,
/// mapped through `Clip.sourcePosition(at:)`. Either way sample `s` sits at timeline time
/// `origin + s / samplesPerSecond`, so trims, stretch and speed map linearly.
struct ClipSource: Sendable {
    /// One sequence per channel.
    var sequences: [SampleSequence]
    /// Rate of the stored samples (for spectrogram frequencies).
    var sampleRate: Double
    /// Samples per timeline second.
    var samplesPerSecond: Double
    /// Timeline time of sample 0.
    var origin: Double
    /// Visible sample range `[lower, upper)` (fractional), including any live tail.
    var visible: Range<Double>
    /// Unflushed recording samples after the sequences (raw source only).
    var tail: [[Float]]?
    var usesRenderCache: Bool

    init(clip tc: TimelineClip, projectRate: Double) {
        let clip = tc.clip
        if clip.hasValidCache(projectRate: projectRate), let cache = clip.renderCache {
            sequences = cache.channels
            sampleRate = cache.sampleRate
            samplesPerSecond = cache.sampleRate
            origin = clip.sourceStart
            visible = ((clip.start - origin) * samplesPerSecond)..<max((clip.end - origin) * samplesPerSecond, (clip.start - origin) * samplesPerSecond)
            tail = nil
            usesRenderCache = true
        } else {
            sequences = clip.channels
            sampleRate = clip.sampleRate
            samplesPerSecond = 1 / clip.timelineSecondsPerSample
            origin = clip.sourceStart
            let tailCount = clip.trimEnd == 0 ? (tc.liveTail?.first?.count ?? 0) : 0
            let upper = Double(clip.sourceLength - clip.trimEnd) + Double(tailCount)
            visible = Double(clip.trimStart)..<max(upper, Double(clip.trimStart))
            tail = tailCount > 0 ? tc.liveTail : nil
            usesRenderCache = false
        }
    }

    /// Fractional sample index at a timeline time.
    @inline(__always) func sample(at t: Double) -> Double { (t - origin) * samplesPerSecond }

    /// Timeline time of a (fractional) sample index.
    @inline(__always) func time(ofSample s: Double) -> Double { origin + s / samplesPerSecond }

    /// Timeline end of the visible audio (includes the live tail).
    var timelineEnd: Double { time(ofSample: visible.upperBound) }
    var timelineStart: Double { time(ofSample: visible.lowerBound) }

    /// Length of the stored sequences.
    var sequenceLength: Int64 { sequences.first?.length ?? 0 }

    /// Reads samples `[start, start+count)` of a channel into `out` (sequence then tail; zeros elsewhere).
    func read(channel: Int, store: BlockStore, from start: Int64, count: Int, into out: UnsafeMutablePointer<Float>) {
        out.update(repeating: 0, count: count)
        guard channel < sequences.count, count > 0 else { return }
        let seqLen = sequences[channel].length
        let seqEnd = min(start + Int64(count), seqLen)
        if seqEnd > start {
            let a = max(start, 0)
            let n = Int(seqEnd - a)
            if n > 0 {
                try? SequenceReader(store: store, sequence: sequences[channel]).read(from: a, count: n, into: out + Int(a - start))
            }
        }
        if let t = tail, channel < t.count {
            let tailSamples = t[channel]
            let tStart = max(start, seqLen)
            let tEnd = min(start + Int64(count), seqLen + Int64(tailSamples.count))
            var i = tStart
            while i < tEnd {
                out[Int(i - start)] = tailSamples[Int(i - seqLen)]
                i += 1
            }
        }
    }
}
