import Accelerate
import Foundation
import SoniqueDSP

/// Live input frames available to monitored tracks during one render call.
struct MonitorFeed {
    var channels: UnsafePointer<UnsafeMutablePointer<Float>>?
    var channelCount: Int
    var frames: Int
    /// Frames already consumed by earlier mixer calls in this output cycle.
    var offset: Int

    static var none: MonitorFeed { MonitorFeed(channels: nil, channelCount: 0, frames: 0, offset: 0) }
}

/// Per-call switches for the mixer.
struct MixContext {
    /// Play clips (false while recording without overdub, or when only monitoring).
    var playClips = true
    var includeMaster = true
    /// Update track meters (false for offline mixdown).
    var meter = true
    var monitor = MonitorFeed.none
}

/// Mixes one block of the timeline: clips (gain × envelope × fades × crossfades) into track
/// buses, live monitor input, the track's real-time effect chain, plugin delay compensation,
/// fader/pan/fold-down into the stereo bus, then the master chain and master gain.
///
/// Shared verbatim by the audio callback and offline mixdown (render determinism). Every
/// operation is element-wise or sample-serial with absolute-time gain evaluation, so output
/// is independent of how a range is split into blocks. Real-time safe: all scratch memory
/// is allocated in `init`; `render` never allocates, locks or retains.
final class TimelineMixer: @unchecked Sendable {
    static let defaultMaxFrames = 4096
    static let maxTrackChannels = 8

    let maxFrames: Int
    private let track: PlanarBuffer
    private let dry: PlanarBuffer
    private let stereo: PlanarBuffer
    private let gains: UnsafeMutablePointer<Float>

    init(maxFrames: Int = TimelineMixer.defaultMaxFrames) {
        self.maxFrames = maxFrames
        track = PlanarBuffer(channels: TimelineMixer.maxTrackChannels, capacity: maxFrames)
        dry = PlanarBuffer(channels: TimelineMixer.maxTrackChannels, capacity: maxFrames)
        stereo = PlanarBuffer(channels: 2, capacity: maxFrames)
        gains = .allocate(capacity: maxFrames)
        gains.initialize(repeating: 0, count: maxFrames)
    }

    deinit { gains.deallocate() }

    /// Renders `frames` (≤ `maxFrames`) timeline samples starting at `start` into the stereo
    /// buffers `out[0]`, `out[1]` (overwritten).
    func render(_ snap: UnsafePointer<SnapshotRT>, start: Int64, frames n: Int, into out: UnsafePointer<UnsafeMutablePointer<Float>>, context ctx: inout MixContext) {
        out[0].update(repeating: 0, count: n)
        out[1].update(repeating: 0, count: n)
        let s = snap.pointee
        for ti in RTRange(0, s.trackCount) {
            renderTrack(s.tracks + ti, sampleRate: s.sampleRate, start: start, frames: n, out: out, ctx: ctx)
        }
        if ctx.includeMaster { runChain(s.masterEffects, s.masterEffectCount, io: out, channels: 2, frames: n) }
        let m = s.masterRuntime
        applyGain(out[0], target: s.masterGain, applied: m.appliedL, hasApplied: m.hasApplied, into: out[0], replace: true, n)
        applyGain(out[1], target: s.masterGain, applied: m.appliedR, hasApplied: m.hasApplied, into: out[1], replace: true, n)
        m.hasApplied = true
        ctx.monitor.offset += n
    }

    // MARK: Tracks

    private func renderTrack(_ tp: UnsafeMutablePointer<TrackRender>, sampleRate: Double, start: Int64, frames n: Int, out: UnsafePointer<UnsafeMutablePointer<Float>>, ctx: MixContext) {
        let t = tp.pointee
        let rt = t.runtime
        let clipsOn = ctx.playClips && t.audible
        let monitorOn = t.isMonitoring && t.audible && ctx.monitor.channels != nil
        guard clipsOn || monitorOn else {
            if ctx.meter { rt.meters.decay(frames: n, sampleRate: sampleRate) }
            return
        }
        let ch = t.channelCount
        track.zero(frames: n, channels: ch)
        if clipsOn { mixClips(t, sampleRate: sampleRate, start: start, frames: n) }
        if monitorOn { addMonitor(t, feed: ctx.monitor, frames: n) }
        // Older projects can hold NaN samples from float files; they must not reach the effects or the output.
        for c in RTRange(0, ch) { VectorOps.silenceNonFinite(track[c], n) }
        runChain(t.effects, t.effectCount, io: UnsafePointer(track.pointers), channels: ch, frames: n)
        if t.compensationDelay > 0, let line = t.compensation {
            line.process(UnsafePointer(track.pointers), channelCount: ch, frames: n, delay: t.compensationDelay)
        }
        stereo.zero(frames: n)
        for c in RTRange(0, ch) {
            applyGain(track[c], target: t.gainL[c], applied: rt.appliedL + c, hasApplied: rt.hasApplied, into: stereo[0], replace: false, n)
            applyGain(track[c], target: t.gainR[c], applied: rt.appliedR + c, hasApplied: rt.hasApplied, into: stereo[1], replace: false, n)
        }
        rt.hasApplied = true
        if ctx.meter {
            rt.meters.update(0, stereo[0], n, sampleRate: sampleRate)
            rt.meters.update(1, stereo[1], n, sampleRate: sampleRate)
        }
        vDSP_vadd(stereo[0], 1, out[0], 1, out[0], 1, vDSP_Length(n))
        vDSP_vadd(stereo[1], 1, out[1], 1, out[1], 1, vDSP_Length(n))
    }

    private func mixClips(_ t: TrackRender, sampleRate: Double, start: Int64, frames n: Int) {
        let end = start + Int64(n)
        // First region that can still be live: running max end > start.
        var lo = 0, hi = t.regionCount
        while lo < hi {
            let mid = (lo + hi) >> 1
            if t.regionMaxEnd[mid] > start { hi = mid } else { lo = mid + 1 }
        }
        var i = lo
        while i < t.regionCount {
            let r = t.regions[i]
            i += 1
            if r.start >= end { break }
            let a = max(r.start, start), b = min(r.end, end)
            if a >= b { continue }
            mixRegion(t.clips + r.clip, region: r, from: a, to: b, dstOffset: Int(a - start), channels: t.channelCount, sampleRate: sampleRate)
        }
    }

    private func mixRegion(_ cp: UnsafeMutablePointer<ClipRender>, region r: RenderRegion, from a: Int64, to b: Int64, dstOffset: Int, channels: Int, sampleRate sr: Double) {
        let clip = cp.pointee
        guard clip.channelCount > 0 else { return }
        let count = Int(b - a)
        let g = clip.gain
        let perSample = r.hasRamps || !g.isConstant(from: Double(a) / sr, to: Double(b - 1) / sr)
        var constant: Float = 0
        if perSample {
            for k in RTRange(0, count) {
                let n = a + Int64(k)
                var v = g.value(at: Double(n) / sr)
                if r.rampA.kind != .none { v *= r.rampA.gain(at: n) }
                if r.rampB.kind != .none { v *= r.rampB.gain(at: n) }
                gains[k] = Float(v)
            }
        } else {
            constant = Float(g.constantValue)
            if constant == 0 { return }
        }
        for c in RTRange(0, channels) {
            let list = clip.channels[min(c, clip.channelCount - 1)]
            let dst = track[c] + dstOffset
            var s = a - clip.timelineStart + clip.sourceOffset
            var k = 0
            if s < 0 {
                let skip = min(Int64(count), -s)
                k += Int(skip)
                s += skip
            }
            while k < count && s < list.length {
                let si = list.span(containing: s)
                let m = Int(min(Int64(count - k), list.starts[si + 1] - s))
                if let p = list.samples[si] {
                    let src = p + Int(s - list.starts[si])
                    if perSample {
                        MixKernels.multiplyAdd(src, gains + k, dst + k, m)
                    } else {
                        MixKernels.multiplyAdd(src, constant, dst + k, m)
                    }
                }
                k += m
                s += Int64(m)
            }
        }
    }

    private func addMonitor(_ t: TrackRender, feed: MonitorFeed, frames n: Int) {
        guard let inputs = feed.channels else { return }
        let available = max(0, min(n, feed.frames - feed.offset))
        guard available > 0 else { return }
        for c in RTRange(0, t.channelCount) {
            let source = Int(t.monitorInputs[c])
            guard source >= 0, source < feed.channelCount else { continue }
            let dst = track[c]
            vDSP_vadd(inputs[source] + feed.offset, 1, dst, 1, dst, 1, vDSP_Length(available))
        }
    }

    // MARK: Effects and gain

    private func runChain(_ slots: UnsafeMutablePointer<EffectSlot>, _ count: Int, io: UnsafePointer<UnsafeMutablePointer<Float>>, channels: Int, frames n: Int) {
        for e in RTRange(0, count) {
            let slot = slots[e]
            let wet = slot.wet
            if wet < 1 {
                if slot.latency > 0, let line = slot.dryDelay {
                    line.process(input: io, output: UnsafePointer(dry.pointers), channelCount: channels, frames: n, delay: slot.latency)
                } else {
                    for c in RTRange(0, channels) { dry[c].update(from: io[c], count: n) }
                }
            }
            slot.processor.process(io, channelCount: channels, frameCount: n)
            // A plug-in that puts out NaN must not silence everything after it until the project is reopened.
            for c in RTRange(0, channels) { VectorOps.silenceNonFinite(io[c], n) }
            if wet < 1 {
                for c in RTRange(0, channels) { MixKernels.wetDry(io[c], dry[c], wet: wet, n) }
            }
        }
    }

    /// `into (+)= src × gain`, ramping from the previously applied gain when it changed.
    @inline(__always)
    private func applyGain(_ src: UnsafePointer<Float>, target: Float, applied: UnsafeMutablePointer<Float>, hasApplied: Bool, into dst: UnsafeMutablePointer<Float>, replace: Bool, _ n: Int) {
        let from = hasApplied ? applied.pointee : target
        applied.pointee = target
        if from == target {
            if replace {
                var g = target
                vDSP_vsmul(src, 1, &g, dst, 1, vDSP_Length(n))
            } else {
                MixKernels.multiplyAdd(src, target, dst, n)
            }
            return
        }
        MixKernels.ramp(src, from: from, to: target, dst, accumulate: !replace, n)
    }
}
