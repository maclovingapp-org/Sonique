import Accelerate
import Foundation

/// Timeline → output rendering shared by the live callback and offline mixdown: walks the
/// transport's play plan (segments, loops, cut preview, scrubbing), mixes each run with the
/// `TimelineMixer`, adds metronome clicks, and — when the playback speed is not exactly 1
/// or a time track is present — converts to output time through the speed stage.
///
/// Real-time safe: everything is preallocated; `render` never allocates or locks.
final class RenderPipeline: @unchecked Sendable {
    let mixer: TimelineMixer
    let metronome: Metronome
    let sampleRate: Double
    /// The strong owner of the speed stage; replaced only while the pipeline is idle.
    private(set) var speedOwner: any PlaybackSpeedProcessor
    unowned(unsafe) private var speedStage: any PlaybackSpeedProcessor
    private let fifo: PlanarBuffer
    private var fifoCount = 0
    private let offsets = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: 2)
    private let fifoOffsets = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: 2)
    private var speedActive = false
    private var lastDirection: Int64 = 1
    private var outputCounter: Int64 = 0
    /// Speed of the current time-track grid cell (evaluated once per cell).
    private var cellSpeed: Double = 1
    private var cellIndex: Int64 = -1

    /// Metronome switches (set by the owning engine on the render thread).
    var metronomeEnabled = false
    var metronomeGain: Float = 0.5

    /// Time-track speed is re-evaluated on this output-sample grid (keeps rendering
    /// independent of the callback's block size).
    static let speedGrid: Int64 = 32

    init(sampleRate: Double, maxFrames: Int = TimelineMixer.defaultMaxFrames, speedProcessor: (any PlaybackSpeedProcessor)? = nil) {
        self.sampleRate = sampleRate
        mixer = TimelineMixer(maxFrames: maxFrames)
        metronome = Metronome(sampleRate: sampleRate)
        let stage = speedProcessor ?? VarispeedProcessor()
        stage.prepare(sampleRate: sampleRate, maximumOutputFrames: maxFrames, channelCount: 2)
        speedOwner = stage
        speedStage = stage
        fifo = PlanarBuffer(channels: 2, capacity: Int(Double(maxFrames) * stage.maximumSpeed) + maxFrames + 1024)
    }

    deinit {
        offsets.deallocate()
        fifoOffsets.deallocate()
    }

    /// Replaces the speed stage (call only while no render is in progress).
    func setSpeedProcessor(_ stage: any PlaybackSpeedProcessor) {
        stage.prepare(sampleRate: sampleRate, maximumOutputFrames: mixer.maxFrames, channelCount: 2)
        speedOwner = stage
        speedStage = stage
        speedActive = false
    }

    /// Forces the speed stage to restart (after a seek or jump).
    func resetSpeedStage() { speedActive = false }

    /// Renders `n` output frames of the transport into `out` (overwritten).
    /// Returns the timeline sample (fractional) audible at the first output frame, with
    /// plugin latency removed, and the timeline samples advanced per output frame.
    func render(_ snap: UnsafePointer<SnapshotRT>, transport t: inout TransportRT, frames n: Int, into out: UnsafePointer<UnsafeMutablePointer<Float>>, context ctx: inout MixContext) -> (playhead: Double, rate: Double) {
        let s = snap.pointee
        let needsSpeed = t.scrubbing || t.speed != 1 || s.hasTimeTrack
        if !needsSpeed {
            speedActive = false
            let playhead = Double(t.position - Int64(s.totalLatency))
            var done = 0
            while done < n {
                guard let run = t.nextRun(maxFrames: min(n - done, mixer.maxFrames), projectEnd: s.projectEnd + Int64(s.totalLatency)) else {
                    for c in RTRange(0, 2) { (out[c] + done).update(repeating: 0, count: n - done) }
                    break
                }
                renderTimeline(snap, run.start, run.count, into: offset(out, done, table: offsets), transport: t, context: &ctx)
                t.advance(run.count)
                done += run.count
            }
            return (playhead, 1)
        }
        return renderWithSpeed(snap, transport: &t, frames: n, into: out, context: &ctx)
    }

    private func renderWithSpeed(_ snap: UnsafePointer<SnapshotRT>, transport t: inout TransportRT, frames n: Int, into out: UnsafePointer<UnsafeMutablePointer<Float>>, context ctx: inout MixContext) -> (playhead: Double, rate: Double) {
        let s = snap.pointee
        let direction = t.direction
        if !speedActive || direction != lastDirection {
            speedStage.reset()
            fifoCount = 0
            speedActive = true
            lastDirection = direction
            outputCounter = 0
            cellIndex = -1
        }
        let dir = Double(direction)
        let playhead = Double(t.position) - dir * (Double(fifoCount) + speedStage.inputLookahead) - Double(s.totalLatency)
        var rate = 0.0
        var done = 0
        while done < n {
            var sub = min(n - done, mixer.maxFrames)
            if s.hasTimeTrack { sub = min(sub, Int(RenderPipeline.speedGrid - outputCounter % RenderPipeline.speedGrid)) }
            let readPosition = Double(t.position) - dir * Double(fifoCount)
            var speed = t.baseSpeed
            if s.hasTimeTrack {
                let cell = outputCounter / RenderPipeline.speedGrid
                if cell != cellIndex {
                    cellIndex = cell
                    cellSpeed = s.timeTrackSpeed(at: readPosition)
                }
                speed *= cellSpeed
            }
            speed = min(speed, speedStage.maximumSpeed)
            if done == 0 { rate = speed * dir }
            let target = offset(out, done, table: offsets)
            if speed < 0.01 || t.ended {
                for c in RTRange(0, 2) { target[c].update(repeating: 0, count: sub) }
            } else {
                let need = speedStage.inputFramesRequired(outputFrames: sub, speed: speed)
                fill(snap, atLeast: need, transport: &t, context: &ctx)
                speedStage.process(input: UnsafePointer(fifo.pointers), inputFrames: need, output: target, outputFrames: sub, channelCount: 2, speed: speed)
                consume(need)
            }
            done += sub
            outputCounter += Int64(sub)
        }
        return (playhead, rate)
    }

    /// Renders timeline audio into the FIFO until it holds at least `need` frames.
    private func fill(_ snap: UnsafePointer<SnapshotRT>, atLeast need: Int, transport t: inout TransportRT, context ctx: inout MixContext) {
        let s = snap.pointee
        while fifoCount < need {
            let room = fifo.capacity - fifoCount
            let want = min(max(need - fifoCount, 512), room, mixer.maxFrames)
            guard want > 0 else { break }
            let dst = offset(UnsafePointer(fifo.pointers), fifoCount, table: fifoOffsets)
            guard let run = t.nextRun(maxFrames: want, projectEnd: s.projectEnd + Int64(s.totalLatency)) else {
                for c in RTRange(0, 2) { dst[c].update(repeating: 0, count: need - fifoCount) }
                fifoCount = need
                break
            }
            renderTimeline(snap, run.start, run.count, into: dst, transport: t, context: &ctx)
            if t.direction < 0 {
                for c in RTRange(0, 2) { vDSP_vrvrs(dst[c], 1, vDSP_Length(run.count)) }
            }
            t.advance(run.count)
            fifoCount += run.count
        }
    }

    private func consume(_ count: Int) {
        let n = min(count, fifoCount)
        let remaining = fifoCount - n
        if remaining > 0 {
            for c in RTRange(0, 2) { memmove(fifo[c], fifo[c] + n, remaining * MemoryLayout<Float>.stride) }
        }
        fifoCount = remaining
    }

    private func renderTimeline(_ snap: UnsafePointer<SnapshotRT>, _ start: Int64, _ count: Int, into out: UnsafePointer<UnsafeMutablePointer<Float>>, transport t: TransportRT, context ctx: inout MixContext) {
        mixer.render(snap, start: start, frames: count, into: out, context: &ctx)
        // "Click While Recording": plain playback has no record start and stays silent.
        if metronomeEnabled, t.recordStart != .max {
            let s = snap.pointee
            metronome.addClicks(from: start, frames: count, secondsPerBeat: s.secondsPerBeat, beatsPerBar: s.beatsPerBar, recordStart: t.recordStart, countInBeats: t.countInBeats, gain: metronomeGain, into: out)
        }
    }

    @inline(__always) private func offset(_ base: UnsafePointer<UnsafeMutablePointer<Float>>, _ by: Int, table: UnsafeMutablePointer<UnsafeMutablePointer<Float>>) -> UnsafePointer<UnsafeMutablePointer<Float>> {
        table[0] = base[0] + by
        table[1] = base[1] + by
        return UnsafePointer(table)
    }
}
