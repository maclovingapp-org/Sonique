import Foundation
import SoniqueCore

/// A recording in progress (main-actor bookkeeping around the writer thread).
@MainActor
final class RecordingSession {
    let writer: RecordingWriter
    let options: RecordingOptions
    var autoStop: Task<Void, Never>?
    var activity: (any NSObjectProtocol)?
    private var reportedDropouts = 0
    private var reportedFailure = false

    init(writer: RecordingWriter, options: RecordingOptions) {
        self.writer = writer
        self.options = options
    }

    func poll(engine: AudioEngine) {
        reportFailure(engine: engine)
        let d = writer.dropoutRanges()
        guard d.count > reportedDropouts else { return }
        for r in d[reportedDropouts...] {
            let n = EngineNotice.recordingDropout(at: r.start)
            engine.notice = n
            engine.emit(.notice(n))
        }
        reportedDropouts = d.count
    }

    /// Tells the person once, as soon as it happens, that the take isn't reaching the disk.
    func reportFailure(engine: AudioEngine) {
        guard !reportedFailure, let message = writer.writeError else { return }
        reportedFailure = true
        let n = EngineNotice.recordingWriteFailed(message)
        engine.notice = n
        engine.emit(.notice(n))
    }
}

/// When a timer recording starts.
public enum TimerRecordingStart: Sendable, Hashable {
    case now
    case at(Date)
    case after(TimeInterval)
}

/// Recording, monitoring and microphone permission.
extension AudioEngine {
    /// Asks for microphone access if it has never been asked (the only TCC prompt).
    @discardableResult
    public func requestMicrophoneAccess() async -> Bool {
        let granted = await MicrophonePermission.request()
        microphoneAccess = MicrophonePermission.status
        return granted
    }

    public var isRecording: Bool { session != nil }

    /// Starts recording. Asks for microphone permission the first time; never opens the
    /// input device without it. Throws `RecordingError` when recording is impossible.
    public func startRecording(_ options: RecordingOptions) async throws {
        guard session == nil else { throw RecordingError.alreadyRecording }
        guard let project, let store else { throw RecordingError.noTracks }
        if MicrophonePermission.status == .notDetermined { await requestMicrophoneAccess() }
        microphoneAccess = MicrophonePermission.status
        guard microphoneAccess == .authorized else { throw RecordingError.microphoneDenied }
        guard resolvedDevice(.input) != nil else { throw RecordingError.noInputDevice }
        let targets = try takeTargets(options, project: project)
        let unit = try openInput()
        let sr = core.sampleRate

        let recordStart: Double
        switch (options.punch, options.placement) {
        case let (punch?, _): recordStart = max(punch.punchTime - punch.crossfade, 0)
        case let (nil, .at(t)), let (nil, .newTracks(t)): recordStart = max(t, 0)
        case (nil, .appendToTracks): recordStart = options.tracks.compactMap { project.track(id: $0)?.endTime }.max() ?? cursor
        }
        let countIn = Double(options.countInBeats) * project.secondsPerBeat
        let preRoll = max(options.leadIn, countIn, options.punch?.preRoll ?? 0)
        let transportStart = recordStart - preRoll
        let plan = RecordingPlan(
            targets: targets, projectRate: sr, transportStart: transportStart, recordStart: recordStart,
            latencyShift: recordingLatencyCompensation, flushInterval: max(settings.recordingFlushInterval, 0.5),
            soundActivation: options.soundActivation, punch: options.punch)

        // Discard anything captured before this take.
        unit.core.captureRing.drain()
        while unit.core.dropouts.pop() != nil {}
        let writer = RecordingWriter(plan: plan, source: CaptureSource(unit.core), store: store)
        let s = RecordingSession(writer: writer, options: options)
        session = s
        capture.arm()
        core.overdub.store(options.overdub ?? settings.overdub)
        core.recording.store(true)
        writer.start()
        s.activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording audio")

        snapshots.flush()
        var cmd = EngineCommand(.play)
        cmd.plan = PlayPlan([PlaySegment(start: sample(transportStart), end: .max)], loop: false, stopAtProjectEnd: false)
        cmd.value = 1
        cmd.capture = true
        cmd.recordStart = sample(recordStart)
        cmd.countInBeats = options.countInBeats
        core.commands.push(cmd)
        setTransport(.recording)
        updateMonitoring()
        updateIdle()
        if output?.isRunning != true {
            // No output device: capture starts immediately.
            capture.startNow()
        }
        if options.countInBeats > 0 {
            countdown = options.countInBeats
            emit(.countdown(options.countInBeats))
        } else {
            emit(.recordingStarted)
        }
        if let duration = options.duration {
            s.autoStop = Task { @MainActor [weak self, weak s] in
                try? await Task.sleep(for: .seconds(duration + preRoll))
                guard let self, let s, !Task.isCancelled, self.session === s else { return }
                self.stopRecording()
            }
        }
    }

    /// Stops recording and returns the new clips (also kept in `lastRecordingResult`).
    @discardableResult
    public func stopRecording() -> RecordingResult {
        guard let s = session else {
            return RecordingResult(clips: [], newTracks: [], dropouts: [], startTime: cursor, duration: 0, punch: nil, latencyCompensation: 0, recoveryJournal: nil)
        }
        session = nil
        s.autoStop?.cancel()
        capture.disarm()
        core.recording.store(false)
        if let input { waitForInputCallbacks(input.core) }
        let result = s.writer.finish()
        s.reportFailure(engine: self)
        core.commands.push(EngineCommand(.stop))
        countdown = nil
        if let a = s.activity { ProcessInfo.processInfo.endActivity(a) }
        lastRecordingResult = result
        setTransport(.stopped)
        emit(.recordingStopped)
        updateMonitoring()
        updateIdle()
        return result
    }

    /// Returns the last take once and forgets it, so a take is committed exactly once whichever path
    /// (Stop, or the `.recordingStopped` event) gets to it first.
    public func takeLastRecordingResult() -> RecordingResult? {
        defer { lastRecordingResult = nil }
        return lastRecordingResult
    }

    /// Timer Record: waits until `start`, records for `duration` seconds, then stops and
    /// returns the result (the app then saves/exports). Cancelling the task stops early.
    public func recordOnTimer(_ options: RecordingOptions, start: TimerRecordingStart, duration: TimeInterval) async throws -> RecordingResult {
        let delay: TimeInterval
        switch start {
        case .now: delay = 0
        case let .at(date): delay = date.timeIntervalSinceNow
        case let .after(seconds): delay = seconds
        }
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
        var o = options
        o.duration = nil
        try await startRecording(o)
        let countIn = Double(o.countInBeats) * (project?.secondsPerBeat ?? 0)
        try? await Task.sleep(for: .seconds(duration + max(o.leadIn, countIn, o.punch?.preRoll ?? 0)))
        return stopRecording()
    }

    /// The recording in progress (committed blocks + pending samples) for live waveforms.
    public func liveRecording() -> LiveRecording? { session?.writer.liveRecording() }

    /// Seconds recorded so far in the current take.
    public var recordedDuration: Double {
        guard let s = session else { return 0 }
        return Double(s.writer.framesRecorded.load(ordering: .relaxed)) / core.sampleRate
    }

    func takeTargets(_ options: RecordingOptions, project: Project) throws -> [TakeTarget] {
        if case .newTracks = options.placement, options.punch == nil {
            return options.newTracks.map { TakeTarget(trackID: UUID(), inputChannels: $0.inputChannels, clipName: options.clipName ?? $0.name, newTrackName: $0.name) }
        }
        let targets = options.tracks.compactMap { id -> TakeTarget? in
            guard let t = project.track(id: id), t.kind == .audio else { return nil }
            var inputs = t.inputChannels
            if inputs.count < t.channelCount { inputs += (inputs.count..<t.channelCount).map { $0 } }
            return TakeTarget(trackID: id, inputChannels: Array(inputs.prefix(max(t.channelCount, 1))), clipName: options.clipName ?? t.name, newTrackName: nil)
        }
        guard !targets.isEmpty else { throw RecordingError.noTracks }
        return targets
    }

    private func waitForInputCallbacks(_ core: InputCore) {
        let start = core.callbackCount.load(ordering: .acquiring)
        let deadline = Date().addingTimeInterval(0.2)
        while core.callbackCount.load(ordering: .acquiring) < start + 2, Date() < deadline {
            usleep(1_000)
        }
    }

    // MARK: Monitoring

    /// Input monitoring or software playthrough is wanted.
    /// Audio Setup's live input level (§1.10): keeps the input open, without monitoring or recording, while
    /// the popover is showing. Needs microphone permission; does nothing without it.
    public func setInputLevelCheck(_ on: Bool) {
        levelCheckWanted = on
        if on, MicrophonePermission.status == .authorized { _ = try? openInput() }
        updateIdle()
    }

    var monitoringWanted: Bool {
        let tracks = project?.tracks.contains { $0.kind == .audio && $0.isMonitoring } ?? false
        return tracks || (settings.softwarePlaythrough && session != nil)
    }

    /// Opens or closes the input for monitoring to match the project's monitor flags.
    func updateMonitoring() {
        let trackMonitoring = project?.tracks.contains { $0.kind == .audio && $0.isMonitoring } ?? false
        let playthrough = settings.softwarePlaythrough && (session != nil || trackMonitoring)
        let wanted = trackMonitoring || playthrough
        core.monitoringActive.store(trackMonitoring)
        core.playthrough.store(playthrough)
        if wanted {
            switch MicrophonePermission.status {
            case .authorized:
                do {
                    let unit = try openInput()
                    unit.core.monitorEnabled.store(true)
                } catch {
                    notice = .deviceError(error.localizedDescription)
                }
            case .notDetermined:
                Task { @MainActor [weak self] in
                    if await self?.requestMicrophoneAccess() == true { self?.updateMonitoring() }
                }
            case .denied, .restricted:
                microphoneAccess = MicrophonePermission.status
            }
        } else {
            input?.core.monitorEnabled.store(false)
        }
        updateIdle()
    }
}
