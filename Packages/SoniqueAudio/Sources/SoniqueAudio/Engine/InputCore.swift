import AudioToolbox
import Foundation
import SoniqueDSP
import Synchronization

/// A gap in the captured input stream (overrun or device discontinuity).
struct DropoutEvent {
    /// Frame index in the capture stream (device rate) where audio is missing.
    var streamFrame: Int64
    /// Number of frames missing (the writer fills them with silence to keep sync).
    var missing: Int64
}

/// Coordinates when input capture starts. The main thread arms a capture generation; the
/// output thread stamps the host time at which transport (or a latency-test preview)
/// starts; the input thread begins writing at the input frame captured at that host time.
final class CaptureControl: @unchecked Sendable {
    /// Host time of the first frame to capture; 0 = not capturing, 1 = immediately.
    let startHost = Atomic<UInt64>(0)
    let generation = Atomic<Int>(0)
    /// Set by the main thread: the output thread stamps `startHost` when transport starts.
    let armedForTransport = AtomicFlag()

    static let immediately: UInt64 = 1

    func arm() {
        generation.add(1, ordering: .releasing)
        startHost.store(0, ordering: .releasing)
        armedForTransport.store(true)
    }

    func startNow() {
        generation.add(1, ordering: .releasing)
        startHost.store(CaptureControl.immediately, ordering: .releasing)
    }

    func disarm() {
        armedForTransport.store(false)
        startHost.store(0, ordering: .releasing)
    }
}

/// Input-callback processing: per-channel meters, capture into the recording ring (with
/// host-time aligned start and dropout detection) and the monitoring ring. Real-time safe.
final class InputCore: @unchecked Sendable {
    let channelCount: Int
    let sampleRate: Double
    let maxFrames: Int
    let planar: PlanarBuffer
    let meters: MeterGroup
    let capture: CaptureControl
    /// Interleaved capture stream for the recording writer / latency measurement.
    let captureRing: SPSCRingBuffer
    let dropouts = SPSCQueue<DropoutEvent>(capacity: 256)
    /// Interleaved stream for monitoring / playthrough (read by the output thread).
    let monitorRing: SPSCRingBuffer
    let monitorEnabled = AtomicFlag()
    let callbackCount = Atomic<Int>(0)
    /// Host time of the most recent callback (device-loss gap estimation).
    let lastCallbackHost = Atomic<UInt64>(0)
    let overruns = Atomic<Int>(0)
    /// AUHAL instance to pull input from (set before the unit starts).
    var unit: AudioUnit?
    private let bufferList: UnsafeMutableAudioBufferListPointer
    private let interleaved: UnsafeMutablePointer<Float>
    private var seenGeneration = -1
    private var capturing = false
    private var streamFrames: Int64 = 0
    private var expectedSampleTime: Double = -1

    /// Seconds of audio the capture ring holds beyond the device buffers (writer stall budget).
    static let captureSeconds = 2.0

    /// Ring capacity (samples) that survives a writer stall of `captureSeconds` at `maxFrames` buffers.
    static func captureCapacity(sampleRate: Double, channels: Int, maxFrames: Int) -> Int {
        (Int((sampleRate * captureSeconds).rounded(.up)) + 4 * maxFrames) * max(channels, 1)
    }

    init(channels: Int, sampleRate: Double, maxFrames: Int = 8192, capture: CaptureControl) {
        channelCount = max(channels, 1)
        self.sampleRate = sampleRate
        self.maxFrames = maxFrames
        self.capture = capture
        planar = PlanarBuffer(channels: channelCount, capacity: maxFrames)
        meters = MeterGroup(count: channelCount)
        captureRing = SPSCRingBuffer(capacity: InputCore.captureCapacity(sampleRate: sampleRate, channels: channelCount, maxFrames: maxFrames))
        monitorRing = SPSCRingBuffer(capacity: max(Int(sampleRate * 0.25), 4 * maxFrames) * channelCount)
        bufferList = AudioBufferList.allocate(maximumBuffers: channelCount)
        interleaved = .allocate(capacity: channelCount * maxFrames)
        interleaved.initialize(repeating: 0, count: channelCount * maxFrames)
    }

    deinit {
        bufferList.unsafeMutablePointer.deallocate()
        interleaved.deallocate()
    }

    /// AUHAL input callback body: pulls the captured frames and ingests them.
    func renderInput(flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, timeStamp: UnsafePointer<AudioTimeStamp>, bus: UInt32, frames: UInt32) -> OSStatus {
        guard let unit, Int(frames) <= maxFrames else { return noErr }
        let n = Int(frames)
        for c in RTRange(0, channelCount) {
            bufferList[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * MemoryLayout<Float>.stride), mData: UnsafeMutableRawPointer(planar[c]))
        }
        let status = AudioUnitRender(unit, flags, timeStamp, bus, frames, bufferList.unsafeMutablePointer)
        if status != noErr {
            // Treat a failed pull as missing audio so recordings keep their timing.
            if capturing { recordGap(Int64(n)) }
            return status
        }
        let ts = timeStamp.pointee
        let hasSampleTime = ts.mFlags.contains(.sampleTimeValid)
        let hasHostTime = ts.mFlags.contains(.hostTimeValid)
        ingest(frames: n, hostTime: hasHostTime ? ts.mHostTime : 0, sampleTime: hasSampleTime ? ts.mSampleTime : -1)
        return noErr
    }

    /// Processes `frames` of planar input already in `planar` (headless tests call this directly).
    func ingest(frames n: Int, hostTime: UInt64, sampleTime: Double) {
        guard n > 0 else { return }
        for c in RTRange(0, channelCount) { meters.update(c, planar[c], n, sampleRate: sampleRate) }
        // Discontinuities in the device clock mean lost input.
        if sampleTime >= 0 {
            if expectedSampleTime >= 0, sampleTime > expectedSampleTime + 0.5, capturing {
                recordGap(Int64((sampleTime - expectedSampleTime).rounded()))
            }
            expectedSampleTime = sampleTime + Double(n)
        }
        captureFrames(n, hostTime: hostTime)
        if monitorEnabled.load() {
            interleave(from: 0, count: n)
            monitorRing.write(interleaved, count: n * channelCount)
        }
        if hostTime != 0 { lastCallbackHost.store(hostTime, ordering: .relaxed) }
        callbackCount.add(1, ordering: .releasing)
    }

    private func captureFrames(_ n: Int, hostTime: UInt64) {
        let start = capture.startHost.load(ordering: .acquiring)
        guard start != 0 else {
            capturing = false
            return
        }
        var first = 0
        let generation = capture.generation.load(ordering: .acquiring)
        if !capturing || generation != seenGeneration {
            if start != CaptureControl.immediately, hostTime != 0 {
                let offset = (Double(start) - Double(hostTime)) / HostClock.ticksPerSecond * sampleRate
                if offset >= Double(n) { return }
                first = max(0, Int(offset.rounded()))
            }
            capturing = true
            seenGeneration = generation
            streamFrames = 0
        }
        let count = n - first
        interleave(from: first, count: count)
        // Write whole frames only, so the ring stays frame-aligned even when it overflows.
        let room = captureRing.availableToWrite / channelCount
        let kept = min(count, room)
        if kept > 0 { captureRing.write(interleaved, count: kept * channelCount) }
        if kept < count {
            overruns.add(1, ordering: .relaxed)
            dropouts.push(DropoutEvent(streamFrame: streamFrames + Int64(kept), missing: Int64(count - kept)))
        }
        streamFrames += Int64(count)
    }

    private func recordGap(_ frames: Int64) {
        guard frames > 0 else { return }
        dropouts.push(DropoutEvent(streamFrame: streamFrames, missing: frames))
        streamFrames += frames
    }

    @inline(__always) private func interleave(from first: Int, count n: Int) {
        let ch = channelCount
        for c in RTRange(0, ch) {
            let src = planar[c] + first
            var dst = interleaved + c
            for i in RTRange(0, n) {
                dst.pointee = src[i]
                dst += ch
            }
        }
    }
}
