import AudioToolbox
import AVFAudio
import CSoniqueAURender
import Foundation
import SoniqueDSP
import Synchronization

/// Runs a hosted Audio Unit inside Sonique's real-time effect racks.
///
/// `prepare` negotiates a non-interleaved Float32 format, allocates the unit's render resources and
/// builds a C render context (preallocated `AudioBufferList`, pull-input block serving our planar
/// buffers, latency-matched dry delay). `process` is a single call into that C context: no
/// allocation, locks, Objective-C messaging or Swift reference counting on the audio thread.
///
/// Bypass and crashed units output the input delayed by the reported latency, so downstream
/// latency compensation stays valid. Parameters from `EffectParameters` are keyed by parameter
/// address (decimal string) and applied on the calling (non-real-time) thread; the key `"bypass"`
/// toggles bypass.
///
/// Contract: `prepare` and `reset` must not run concurrently with `process` (engine rule).
public final class AudioUnitProcessor: RealtimeProcessor, @unchecked Sendable {
    /// The reserved `EffectParameters` key that toggles bypass (1 = bypassed).
    public static let bypassKey = "bypass"

    public let host: AudioUnitHost

    private let context = Atomic<OpaquePointer?>(nil)
    private let bypassed = Atomic<Bool>(false)
    private let invalidated = Atomic<Bool>(false)
    private let latency = Atomic<Int>(0)
    private let tail = Atomic<Int>(0)
    private let errorCount = Atomic<Int>(0)
    private let control = Mutex<PreparedFormat?>(nil)
    private var latencyObservation: NSKeyValueObservation?

    /// The format the unit is currently allocated for.
    public struct PreparedFormat: Sendable, Hashable {
        public var sampleRate: Double
        public var maximumFrames: Int
        /// Channels the host passes to `process`.
        public var channelCount: Int
        /// Channels the unit actually runs with (it may only support mono or stereo).
        public var unitInputChannels: Int
        public var unitOutputChannels: Int
    }

    /// The most recent `prepare` failure, if any (the processor then passes audio through).
    public private(set) var lastError: AudioUnitHostError? {
        get { errorState.withLock { $0 } }
        set { errorState.withLock { $0 = newValue } }
    }
    private let errorState = Mutex<AudioUnitHostError?>(nil)

    public init(host: AudioUnitHost) {
        self.host = host
        host.addInvalidationHandler { [weak self] _ in self?.invalidated.store(true, ordering: .releasing) }
        latencyObservation = host.audioUnit.observe(\.latency, options: [.new]) { [weak self] unit, _ in
            self?.publishLatency(seconds: unit.latency)
        }
        AudioUnitCrashWatcher.shared.register(self)
    }

    deinit {
        AudioUnitCrashWatcher.shared.unregister(self)
        latencyObservation?.invalidate()
        if let ctx = context.exchange(nil, ordering: .acquiringAndReleasing) { SQAURenderContextDestroy(ctx) }
    }

    // MARK: State visible to the UI and engine

    public var isBypassed: Bool {
        get { bypassed.load(ordering: .relaxed) }
        set { bypassed.store(newValue, ordering: .relaxed) }
    }

    /// True once the plug-in crashed; audio then passes through (latency-matched).
    public var isInvalidated: Bool { invalidated.load(ordering: .acquiring) || renderDetectedInvalidation }

    /// The render path saw `kAudioComponentErr_InstanceInvalidated`.
    var renderDetectedInvalidation: Bool {
        guard let ctx = context.load(ordering: .acquiring) else { return false }
        return SQAURenderContextIsInvalidated(ctx)
    }

    /// True after a successful `prepare`.
    public var isPrepared: Bool { context.load(ordering: .acquiring) != nil }

    /// Render calls that returned an error since `prepare`.
    public var renderErrorCount: Int { errorCount.load(ordering: .relaxed) }

    public var preparedFormat: PreparedFormat? { control.withLock { $0 } }

    public var latencyFrames: Int { latency.load(ordering: .relaxed) }

    public var tailFrames: Int { tail.load(ordering: .relaxed) }

    // MARK: RealtimeProcessor

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        let requested = (sampleRate, max(maximumFrames, 1), max(channelCount, 1))
        control.withLock { current in
            if let current, current.sampleRate == requested.0, current.maximumFrames == requested.1,
               current.channelCount == requested.2, context.load(ordering: .acquiring) != nil {
                return
            }
            do throws(AudioUnitHostError) {
                current = try configure(sampleRate: requested.0, maximumFrames: requested.1, channelCount: requested.2)
                lastError = nil
            } catch {
                current = nil
                lastError = error
                PluginsLog.hosting.error("prepare failed for \(self.host.componentID.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    public func setParameters(_ parameters: EffectParameters) {
        if let bypass = parameters[Self.bypassKey]?.number { isBypassed = bypass >= 0.5 }
        host.apply(parameters)
    }

    public func reset() {
        host.audioUnit.reset()
        if let ctx = context.load(ordering: .acquiring) { SQAURenderContextReset(ctx) }
    }

    public func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        guard frameCount > 0, let ctx = context.load(ordering: .acquiring) else { return }
        let dry = bypassed.load(ordering: .relaxed) || invalidated.load(ordering: .relaxed)
        let status = SQAURenderProcess(ctx, channels, UInt32(channelCount), UInt32(frameCount), dry ? SQAURenderModeDry : SQAURenderModeProcess)
        if status != 0 { errorCount.add(1, ordering: .relaxed) }
    }

    // MARK: Configuration (control thread)

    private func configure(sampleRate: Double, maximumFrames: Int, channelCount: Int) throws(AudioUnitHostError) -> PreparedFormat {
        let signpost = PluginsLog.signposter.beginInterval("AU prepare")
        defer { PluginsLog.signposter.endInterval("AU prepare", signpost) }
        let unit = host.audioUnit
        let id = host.componentID
        if host.isInvalidated { throw .invalidated(id) }
        if unit.renderResourcesAllocated { unit.deallocateRenderResources() }
        if let old = context.exchange(nil, ordering: .acquiringAndReleasing) { SQAURenderContextDestroy(old) }

        let hasInput = host.kind.takesInput && unit.inputBusses.count > 0
        guard unit.outputBusses.count > 0 else { throw .unsupportedFormat(id, channels: channelCount, sampleRate: sampleRate) }
        var negotiated: Int?
        for candidate in [channelCount, 2, 1] where negotiated == nil {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(candidate)) else { continue }
            do {
                if hasInput { try unit.inputBusses[0].setFormat(format) }
                try unit.outputBusses[0].setFormat(format)
                negotiated = candidate
            } catch {
                continue
            }
        }
        guard let unitChannels = negotiated else { throw .unsupportedFormat(id, channels: channelCount, sampleRate: sampleRate) }
        unit.maximumFramesToRender = AUAudioFrameCount(maximumFrames)
        if hasInput { unit.inputBusses[0].isEnabled = true }
        do {
            try unit.allocateRenderResources()
        } catch {
            throw .renderResourcesFailed(id, status: Int32(truncatingIfNeeded: (error as NSError).code))
        }
        let latencyFrames = Self.frames(unit.latency, sampleRate: sampleRate)
        // The block object itself (not a Swift thunk around it) so the C context calls it directly.
        guard let block = unit.value(forKey: "renderBlock") as AnyObject? else {
            throw .renderResourcesFailed(id, status: -1)
        }
        let maxLatency = max(latencyFrames * 2, Int(sampleRate / 2), 1)
        guard let ctx = SQAURenderContextCreate(
            Unmanaged.passUnretained(block).toOpaque(), UInt32(channelCount), UInt32(hasInput ? unitChannels : 0),
            UInt32(unitChannels), UInt32(maximumFrames), UInt32(clamping: maxLatency)
        ) else {
            throw .renderResourcesFailed(id, status: -1)
        }
        SQAURenderContextSetLatency(ctx, UInt32(clamping: latencyFrames))
        latency.store(latencyFrames, ordering: .relaxed)
        tail.store(Self.frames(host.tailTime, sampleRate: sampleRate), ordering: .relaxed)
        errorCount.store(0, ordering: .relaxed)
        context.store(ctx, ordering: .releasing)
        return PreparedFormat(sampleRate: sampleRate, maximumFrames: maximumFrames, channelCount: channelCount, unitInputChannels: hasInput ? unitChannels : 0, unitOutputChannels: unitChannels)
    }

    private func publishLatency(seconds: TimeInterval) {
        guard let rate = preparedFormat?.sampleRate else { return }
        let frames = Self.frames(seconds, sampleRate: rate)
        latency.store(frames, ordering: .relaxed)
        if let ctx = context.load(ordering: .acquiring) { SQAURenderContextSetLatency(ctx, UInt32(clamping: frames)) }
    }

    static func frames(_ seconds: TimeInterval, sampleRate: Double) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        // Delay lines are allocated from this: a plug-in reporting nonsense must not ask for gigabytes.
        return Int((min(seconds, 60) * sampleRate).rounded())
    }
}
