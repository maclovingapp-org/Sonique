import CoreAudio
import Foundation
import Observation
import os
import SoniqueCore
import SoniqueDSP
import Synchronization

/// The audio engine facade the UI binds to: devices, transport, recording, monitoring,
/// meters, preview and latency measurement. All methods run on the main actor; the real-time
/// work happens in `EngineCore` (output callback), `InputCore` (input callback) and helper
/// threads, which this class configures through lock-free channels.
///
/// Idle cost is zero: when nothing plays, records, monitors or previews, the output unit is
/// stopped, the input device is closed, and no timers or threads run.
@MainActor
@Observable
public final class AudioEngine {
    public enum TransportState: String, Sendable, Hashable {
        case stopped, playing, paused, recording
    }

    public enum ScrubMode: Sendable, Hashable {
        /// Audio follows the pointer speed (varispeed, forwards or backwards).
        case scrub
        /// Plays at normal speed, jumping to the pointer when it moves away.
        case seek
    }

    // MARK: Observable state

    public internal(set) var transportState: TransportState = .stopped
    public internal(set) var outputDevices: [AudioDeviceInfo] = []
    public internal(set) var inputDevices: [AudioDeviceInfo] = []
    public internal(set) var currentOutputDevice: AudioDeviceInfo?
    public internal(set) var currentInputDevice: AudioDeviceInfo?
    /// Reported output latency (device + stream + safety offset + buffer).
    public internal(set) var outputLatency: DeviceLatency?
    public internal(set) var inputLatency: DeviceLatency?
    public internal(set) var microphoneAccess: MicrophoneAccess
    /// Count-in beats remaining before recording starts (3, 2, 1), nil otherwise.
    public internal(set) var countdown: Int?
    public internal(set) var isPreviewing = false
    /// True while the input device is open ("Listening" indicator).
    public internal(set) var isInputOpen = false
    /// Latest non-modal notice (device fallback, dropout…).
    public internal(set) var notice: EngineNotice?
    /// The most recent finished recording (also set when a timed/auto-stopped take ends).
    public internal(set) var lastRecordingResult: RecordingResult?
    /// Timeline cursor: where playback starts by default and where Stop leaves the playhead.
    public var cursor: Double = 0
    /// Engine configuration; assigning applies it.
    public var settings: EngineSettings {
        didSet { applySettings(from: oldValue) }
    }

    /// Play-at-speed factor, 0.01…3 (applies immediately while playing).
    public var playbackSpeed: Double {
        get { storedSpeed }
        set {
            storedSpeed = min(max(newValue, 0.01), 3)
            var cmd = EngineCommand(.setSpeed)
            cmd.value = storedSpeed
            core.commands.push(cmd)
        }
    }

    private var storedSpeed: Double = 1

    /// Replaces the play-at-speed stage (e.g. a pitch-preserving stretcher). Applied while
    /// stopped; nil restores the default varispeed.
    public var speedProcessor: (any PlaybackSpeedProcessor)? {
        didSet { replaceCore(sampleRate: core.sampleRate) }
    }

    // MARK: Non-observed

    /// Meter readouts for the UI to poll at display rate.
    @ObservationIgnored public let meters = EngineMeters()
    /// Engine events (transport, countdown, notices).
    @ObservationIgnored public let events: AsyncStream<EngineEvent>
    @ObservationIgnored let eventSink: AsyncStream<EngineEvent>.Continuation
    @ObservationIgnored let factory: RealtimeEffectFactory
    @ObservationIgnored var core: EngineCore
    @ObservationIgnored let capture = CaptureControl()
    @ObservationIgnored let snapshots: SnapshotService
    @ObservationIgnored var analyzer: MeteringAnalyzer
    @ObservationIgnored var prefetcher: Prefetcher?
    @ObservationIgnored let sharedPlayhead = AtomicDouble()
    @ObservationIgnored let storeBox = LockedBox<BlockStore?>(nil)
    @ObservationIgnored var output: OutputUnit?
    @ObservationIgnored var input: InputUnit?
    /// Audio Setup is showing the input level.
    @ObservationIgnored var levelCheckWanted = false
    @ObservationIgnored var bridge: InputBridge?
    @ObservationIgnored var listener: HardwareListener?
    @ObservationIgnored var project: Project?
    @ObservationIgnored var store: BlockStore?
    @ObservationIgnored var session: RecordingSession?
    @ObservationIgnored var pollTask: Task<Void, Never>?
    @ObservationIgnored var lastEndedCount = 0
    @ObservationIgnored var previewID = 0
    @ObservationIgnored var measuring = false
    @ObservationIgnored var hoggedDevice: AudioObjectID?
    @ObservationIgnored static let log = Logger(subsystem: "com.macloving.sonique", category: "AudioEngine")

    /// - Parameters:
    ///   - settings: persisted configuration.
    ///   - effectFactory: creates real-time processors (built-ins and Audio Units).
    ///   - observeHardware: register Core Audio device listeners (off in headless tests).
    public init(settings: EngineSettings = EngineSettings(), effectFactory: @escaping RealtimeEffectFactory = RealtimeEffects.registryFactory, observeHardware: Bool = true) {
        self.settings = settings
        factory = effectFactory
        microphoneAccess = MicrophonePermission.status
        let (stream, sink) = AsyncStream<EngineEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        events = stream
        eventSink = sink
        let c = EngineCore(sampleRate: 48_000, capture: capture)
        core = c
        analyzer = MeteringAnalyzer(ring: c.meterRing, sampleRate: 48_000)
        snapshots = SnapshotService(factory: effectFactory)
        snapshots.attach(c.snapshots)
        applyCoreSettings()
        let service = snapshots
        let playhead = sharedPlayhead
        let box = storeBox
        prefetcher = Prefetcher(
            snapshots: { service.currentSnapshot },
            playhead: { playhead.load() },
            onPressure: { _ in
                service.trimCaches()
                box.value?.trimCaches(keeping: 32)
            })
        meters.engine = self
        if observeHardware {
            listener = HardwareListener { [weak self] event in
                Task { @MainActor in self?.handleHardware(event) }
            }
            refreshDevices()
        }
    }

    // MARK: Project

    /// Publishes the project to the engine. Snapshot builds run off the main thread and are
    /// coalesced, so calling this on every edit is cheap.
    public func setProject(_ project: Project, store: BlockStore) {
        let rateChanged = project.sampleRate != core.sampleRate
        self.project = project
        self.store = store
        storeBox.value = store
        if rateChanged { replaceCore(sampleRate: project.sampleRate) }
        snapshots.request(project: project, store: store, options: snapshotOptions())
        updateMonitoring()
    }

    func snapshotOptions() -> SnapshotOptions {
        var o = SnapshotOptions()
        o.soloMode = settings.soloMode
        o.maxFrames = core.maxFrames
        return o
    }

    /// Project sample rate the engine renders at.
    public var sampleRate: Double { core.sampleRate }

    /// Current playhead in timeline seconds, compensated for output latency. Cheap; read it
    /// at display rate (it is not observable).
    public var playheadTime: Double {
        guard transportState != .stopped else { return cursor }
        let r = core.playhead.read()
        var sample = r.sample
        if r.hostTime != 0, r.samplesPerSecond != 0 {
            let latency = outputLatency?.hardwareSeconds ?? 0
            let elapsed = (Double(HostClock.now()) - Double(r.hostTime)) / HostClock.ticksPerSecond - latency
            let maxAhead = Double(core.maxFrames) / core.sampleRate
            sample += min(max(elapsed, -1), maxAhead) * r.samplesPerSecond
        }
        return max(sample / core.sampleRate, 0)
    }

    /// Fraction of the I/O buffer the render callback used (smoothed, and recent peak).
    public var renderLoad: (average: Double, peak: Double) { (core.load.load(), core.peakLoad.load()) }

    // MARK: Settings

    func applySettings(from old: EngineSettings) {
        applyCoreSettings()
        if old.soloMode != settings.soloMode, let project, let store {
            snapshots.request(project: project, store: store, options: snapshotOptions())
        }
        if old.outputDeviceUID != settings.outputDeviceUID || old.exclusiveMode != settings.exclusiveMode { reopenOutput() }
        if old.inputDeviceUID != settings.inputDeviceUID { reopenInput() }
        if old.bufferFrames != settings.bufferFrames || old.deviceSampleRate != settings.deviceSampleRate { configureDevices() }
        if old.softwarePlaythrough != settings.softwarePlaythrough { updateMonitoring() }
    }

    func applyCoreSettings() {
        core.overdub.store(settings.overdub)
        core.metronomeEnabled.store(settings.metronomeEnabled)
        core.metronomeGain.store(Decibels.toLinear(settings.metronomeGainDB))
    }

    /// Replaces the render core (sample-rate or speed-stage change). Stops playback.
    func replaceCore(sampleRate: Double) {
        if session != nil { _ = stopRecording() }
        stop()
        let wasRunning = output?.isRunning ?? false
        output?.stop()
        output = nil
        analyzer.stop()
        let c = EngineCore(sampleRate: sampleRate, capture: capture, speedProcessor: speedProcessor)
        core = c
        analyzer = MeteringAnalyzer(ring: c.meterRing, sampleRate: sampleRate)
        snapshots.attach(c.snapshots)
        applyCoreSettings()
        lastEndedCount = 0
        if let bridge { c.inputs.publish(bridge, view: Unmanaged.passUnretained(bridge).toOpaque()) }
        snapshots.republish()
        if wasRunning { ensureOutput() }
    }

    // MARK: Events and polling

    func emit(_ event: EngineEvent) { eventSink.yield(event) }

    func setTransport(_ state: TransportState) {
        guard state != transportState else { return }
        transportState = state
        emit(.transportChanged(state))
        if state != .stopped { startPolling() }
    }

    /// Polls the render thread's atomics at ~30 Hz, only while something is running.
    func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, pollOnce() else { break }
                try? await Task.sleep(for: .milliseconds(33))
            }
            self?.pollTask = nil
        }
    }

    /// One poll step; returns whether polling should continue.
    func pollOnce() -> Bool {
        sharedPlayhead.store(playheadTime)
        let ended = core.endedCount.load(ordering: .acquiring)
        if ended != lastEndedCount {
            lastEndedCount = ended
            if transportState == .playing || transportState == .paused {
                setTransport(.stopped)
                emit(.reachedEnd)
                updateIdle()
            }
        }
        if transportState == .recording {
            let c = core.countdown.load(ordering: .relaxed)
            let value: Int? = c > 0 ? c : nil
            if value != countdown {
                countdown = value
                if let value { emit(.countdown(value)) } else { emit(.recordingStarted) }
            }
            session?.poll(engine: self)
        }
        if isPreviewing, core.previewFinished.load(ordering: .acquiring) == previewID {
            isPreviewing = false
            core.previews.publish(nil, view: nil)
            emit(.previewFinished)
            updateIdle()
        }
        return transportState != .stopped || isPreviewing
    }

    /// Starts or stops the output/input units, metering and prefetching to match demand.
    func updateIdle() {
        let monitoring = monitoringWanted
        let needsOutput = transportState != .stopped || isPreviewing || monitoring || measuring
        if needsOutput {
            ensureOutput()
        } else {
            output?.stop()
            analyzer.stop()
            core.meteringEnabled.store(false)
            releaseHogIfNeeded()
            snapshots.reclaim()
            core.snapshots.reclaim()
        }
        if transportState == .playing || transportState == .recording { prefetcher?.start() } else { prefetcher?.stop() }
        let needsInput = session != nil || monitoring || measuring || levelCheckWanted
        if !needsInput { closeInput() }
    }
}
