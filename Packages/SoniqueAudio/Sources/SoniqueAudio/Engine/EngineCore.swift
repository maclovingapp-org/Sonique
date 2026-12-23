import Accelerate
import Foundation
import SoniqueDSP
import Synchronization

/// Everything the output (render) callback does, independent of Core Audio so it can be
/// driven headlessly: `renderOutput` is exactly what the AUHAL render callback calls.
///
/// Per cycle: drain transport commands → acquire the render snapshot, preview and input
/// bridge (lock-free exchanges) → render the transport through the shared `RenderPipeline`
/// (or only monitored input while stopped) → add preview and software playthrough → master
/// meters and the metering ring → write device channels → publish the playhead.
final class EngineCore: @unchecked Sendable {
    let sampleRate: Double
    let maxFrames: Int
    let pipeline: RenderPipeline
    let snapshots = RealtimeExchange<RenderSnapshot>()
    let previews = RealtimeExchange<PreviewSource>()
    let inputs = RealtimeExchange<InputBridge>()
    let commands = SPSCQueue<EngineCommand>(capacity: 256)
    let capture: CaptureControl

    // Published to other threads.
    let masterMeters = MeterGroup(count: 2)
    let playhead = PlayheadPublisher()
    let phase = Atomic<UInt8>(0)
    let endedCount = Atomic<Int>(0)
    let countdown = Atomic<Int>(0)
    let previewFinished = Atomic<Int>(0)
    let load = AtomicDouble()
    let peakLoad = AtomicDouble()
    /// Interleaved stereo copy of the output for the metering thread.
    let meterRing: SPSCRingBuffer
    let meteringEnabled = AtomicFlag()

    // Settings mirrored for the render thread.
    let overdub = AtomicFlag(true)
    let playthrough = AtomicFlag(false)
    let monitoringActive = AtomicFlag(false)
    let recording = AtomicFlag(false)
    let metronomeEnabled = AtomicFlag(false)
    let metronomeGain = AtomicDouble(0.5)

    // Render-thread state.
    private var transport = TransportRT()
    private let work: PlanarBuffer
    private let interleaved: UnsafeMutablePointer<Float>
    private let slice = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: 32)
    private var lastPreviewID = 0
    private var previewPosition = 0
    private var captureOnStart = false
    private var lastPlayhead: Double = 0

    init(sampleRate: Double, maxFrames: Int = TimelineMixer.defaultMaxFrames, capture: CaptureControl = CaptureControl(), speedProcessor: (any PlaybackSpeedProcessor)? = nil) {
        self.sampleRate = sampleRate
        self.maxFrames = maxFrames
        self.capture = capture
        pipeline = RenderPipeline(sampleRate: sampleRate, maxFrames: maxFrames, speedProcessor: speedProcessor)
        work = PlanarBuffer(channels: 2, capacity: maxFrames)
        interleaved = .allocate(capacity: 2 * maxFrames)
        interleaved.initialize(repeating: 0, count: 2 * maxFrames)
        meterRing = SPSCRingBuffer(capacity: Int(sampleRate) * 2)
    }

    deinit {
        interleaved.deallocate()
        slice.deallocate()
    }

    var transportPhase: TransportRT.Phase { TransportRT.Phase(rawValue: phase.load(ordering: .acquiring)) ?? .stopped }

    // MARK: Render callback

    /// Renders `frames` into `channelCount` device buffers.
    func renderOutput(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frames: Int, hostTime: UInt64) {
        let started = HostClock.now()
        drainCommands()
        let snapRaw = snapshots.acquire()
        let snap = snapRaw.map { UnsafePointer($0.assumingMemoryBound(to: SnapshotRT.self)) }
        var done = 0
        while done < frames {
            let n = min(frames - done, maxFrames)
            let sliceHost = hostTime == 0 ? 0 : hostTime + HostClock.ticks(seconds: Double(done) / sampleRate)
            renderSlice(snap, frames: n, hostTime: sliceHost)
            for c in RTRange(0, channelCount) { slice[c] = channels[c] + done }
            writeDevice(UnsafePointer(slice), channelCount: channelCount, frames: n)
            done += n
        }
        snapshots.release()
        phase.store(transport.phase.rawValue, ordering: .releasing)
        let elapsed = HostClock.seconds(HostClock.now() - started)
        let budget = Double(frames) / sampleRate
        if budget > 0 {
            let ratio = elapsed / budget
            load.store(load.load() * 0.9 + ratio * 0.1)
            peakLoad.store(max(peakLoad.load() * 0.999, ratio))
        }
    }

    private func renderSlice(_ snap: UnsafePointer<SnapshotRT>?, frames n: Int, hostTime: UInt64) {
        let out = UnsafePointer(work.pointers)
        out[0].update(repeating: 0, count: n)
        out[1].update(repeating: 0, count: n)
        let isRecording = recording.load()
        var ctx = MixContext()
        ctx.playClips = !(isRecording && !overdub.load())
        let bridgeRaw = inputs.acquire()
        let wantsInput = monitoringActive.load() || playthrough.load()
        if let bridgeRaw, wantsInput {
            Unmanaged<InputBridge>.fromOpaque(bridgeRaw)._withUnsafeGuaranteedRef { b in
                let produced = b.pull(frames: n)
                ctx.monitor = MonitorFeed(channels: UnsafePointer(b.output.pointers), channelCount: b.channelCount, frames: produced, offset: 0)
            }
        }
        if let snap {
            pipeline.metronomeEnabled = metronomeEnabled.load()
            pipeline.metronomeGain = Float(metronomeGain.load())
            if transport.phase == .playing {
                if captureOnStart {
                    captureOnStart = false
                    if capture.armedForTransport.load() {
                        capture.startHost.store(hostTime == 0 ? CaptureControl.immediately : hostTime, ordering: .releasing)
                    }
                }
                let r = pipeline.render(snap, transport: &transport, frames: n, into: out, context: &ctx)
                lastPlayhead = r.playhead
                playhead.publish(sample: r.playhead, hostTime: hostTime, samplesPerSecond: r.rate * sampleRate)
                publishCountdown(snap)
                if transport.ended {
                    transport.phase = .stopped
                    endedCount.add(1, ordering: .releasing)
                }
            } else {
                playhead.publish(sample: lastPlayhead, hostTime: hostTime, samplesPerSecond: 0)
                if ctx.monitor.channels != nil, monitoringActive.load() {
                    ctx.playClips = false
                    pipeline.mixer.render(snap, start: 0, frames: n, into: out, context: &ctx)
                }
            }
        }
        if let bridgeRaw, playthrough.load(), ctx.monitor.frames > 0 {
            Unmanaged<InputBridge>.fromOpaque(bridgeRaw)._withUnsafeGuaranteedRef { b in
                let k = min(n, ctx.monitor.frames)
                vDSP_vadd(b.output[0], 1, out[0], 1, out[0], 1, vDSP_Length(k))
                let right = b.channelCount > 1 ? b.output[1] : b.output[0]
                vDSP_vadd(right, 1, out[1], 1, out[1], 1, vDSP_Length(k))
            }
        }
        inputs.release()
        mixPreview(into: out, frames: n, hostTime: hostTime)
        masterMeters.update(0, out[0], n, sampleRate: sampleRate)
        masterMeters.update(1, out[1], n, sampleRate: sampleRate)
        if meteringEnabled.load() {
            var l = UnsafePointer(out[0]), r = UnsafePointer(out[1])
            var d = interleaved
            for _ in RTRange(0, n) {
                d.pointee = l.pointee
                (d + 1).pointee = r.pointee
                d += 2
                l += 1
                r += 1
            }
            meterRing.write(interleaved, count: 2 * n)
        }
    }

    private func mixPreview(into out: UnsafePointer<UnsafeMutablePointer<Float>>, frames n: Int, hostTime: UInt64) {
        guard let raw = previews.acquire() else {
            previews.release()
            return
        }
        Unmanaged<PreviewSource>.fromOpaque(raw)._withUnsafeGuaranteedRef { src in
            if src.id != lastPreviewID {
                lastPreviewID = src.id
                previewPosition = 0
                if src.alignsCapture, capture.armedForTransport.load() {
                    capture.startHost.store(hostTime == 0 ? CaptureControl.immediately : hostTime, ordering: .releasing)
                }
            }
            let k = min(n, src.frames - previewPosition)
            if k > 0 {
                vDSP_vadd(src.pointers[0] + previewPosition, 1, out[0], 1, out[0], 1, vDSP_Length(k))
                let right = src.channelCount > 1 ? src.pointers[1] : src.pointers[0]
                vDSP_vadd(right + previewPosition, 1, out[1], 1, out[1], 1, vDSP_Length(k))
                previewPosition += k
            }
            if previewPosition >= src.frames, previewFinished.load(ordering: .relaxed) != src.id {
                previewFinished.store(src.id, ordering: .releasing)
            }
        }
        previews.release()
    }

    private func writeDevice(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frames n: Int) {
        guard channelCount > 0 else { return }
        if channelCount == 1 {
            var half: Float = 0.5
            vDSP_vasm(work[0], 1, work[1], 1, &half, channels[0], 1, vDSP_Length(n))
            return
        }
        channels[0].update(from: work[0], count: n)
        channels[1].update(from: work[1], count: n)
        for c in RTRange(2, max(channelCount, 2)) { channels[c].update(repeating: 0, count: n) }
    }

    private func publishCountdown(_ snap: UnsafePointer<SnapshotRT>) {
        guard transport.countInBeats > 0, transport.recordStart != .max else {
            countdown.store(0, ordering: .relaxed)
            return
        }
        let beat = snap.pointee.secondsPerBeat * sampleRate
        let remaining = (Double(transport.recordStart) - lastPlayhead) / beat
        countdown.store(remaining > 0 ? Int(remaining.rounded(.up)) : 0, ordering: .relaxed)
    }

    // MARK: Commands

    private func drainCommands() {
        while let cmd = commands.pop() {
            switch cmd.kind {
            case .play:
                transport.start(cmd.plan)
                transport.speed = cmd.value > 0 ? cmd.value : 1
                transport.recordStart = cmd.recordStart
                transport.countInBeats = cmd.countInBeats
                captureOnStart = cmd.capture
                pipeline.resetSpeedStage()
                lastPlayhead = Double(transport.position)
            case .stop:
                transport.phase = .stopped
                transport.scrubbing = false
                transport.recordStart = .max
                transport.countInBeats = 0
                captureOnStart = false
                countdown.store(0, ordering: .relaxed)
            case .pause:
                if transport.phase == .playing { transport.phase = .paused }
            case .resume:
                if transport.phase == .paused { transport.phase = .playing }
            case .seek:
                transport.seek(to: cmd.sample)
                pipeline.resetSpeedStage()
                lastPlayhead = Double(cmd.sample)
            case .setSpeed:
                transport.speed = min(max(cmd.value, 0.01), 3)
            case .scrubStart:
                transport.phase = .playing
                transport.plan = PlayPlan()
                transport.ended = false
                transport.scrubbing = true
                transport.scrubVelocity = cmd.value
                transport.seekMode = cmd.capture
                transport.position = max(cmd.sample, 0)
                transport.recordStart = .max
                pipeline.resetSpeedStage()
                lastPlayhead = Double(transport.position)
            case .scrubUpdate:
                transport.scrubVelocity = transport.seekMode ? (cmd.value < 0 ? -1 : 1) : cmd.value
                let jump = transport.seekMode ? sampleRate * 0.1 : sampleRate * 0.5
                if abs(Double(cmd.sample) - lastPlayhead) > jump {
                    transport.position = max(cmd.sample, 0)
                    pipeline.resetSpeedStage()
                }
            case .scrubStop:
                transport.scrubbing = false
                transport.phase = .stopped
            }
        }
    }
}
