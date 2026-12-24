import AppKit
import SoniqueAudio
import SoniqueCore
import SoniqueDSP

extension DocumentModel {
    // MARK: Lifecycle

    func startAudio() {
        engine.setProject(project, store: store.blocks)
        let events = engine.events
        engineTasks.append(Task { @MainActor [weak self] in
            for await e in events {
                guard let self else { return }
                self.handle(e)
            }
        })
        // Keep engine settings in step with preferences.
        observePreferences()
    }

    private func observePreferences() {
        withObservationTracking {
            _ = settings.prefs.audio
            _ = settings.prefs.playback
            _ = settings.prefs.recording
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.engine.settings = self.settings.prefs.engineSettings(base: self.engine.settings)
                self.observePreferences()
            }
        }
    }

    func projectAudioChanged() {
        timeline.contentDuration = project.duration
        engine.setProject(project, store: store.blocks)
        scheduleClipRenders()
        syncAudioUnits()
    }

    private func handle(_ e: EngineEvent) {
        switch e {
        case .reachedEnd:
            playbackEnded()
        case .countdown:
            break
        case .recordingStopped:
            // A timer or auto-stop ended the take; Stop commits its own take first.
            if let r = engine.takeLastRecordingResult() { commitRecording(r) }
        case let .notice(n):
            switch n {
            case let .outputDeviceLost(name, fallback): banner(Banner("“\(name)” was disconnected. Playing through \(fallback ?? "the default output").", style: .warning))
            case let .inputDeviceLost(name, fallback, rec): banner(Banner("“\(name)” was disconnected. \(rec ? "Recording continues" : "Input continues") on \(fallback ?? "the default input").", style: .warning))
            case let .recordingDropout(at): banner(Banner(String(format: "Audio dropped out at %.2f s. It is marked on the “Recording dropouts” track.", at), style: .warning))
            case let .recordingWriteFailed(msg): banner(Banner("Sonique can't write the recording to disk. Stop, free up space, then check the end of the take.", style: .error, details: msg))
            case let .deviceError(msg): banner(Banner("The audio device stopped working. Check it in Audio Setup.", style: .error, details: msg))
            }
        case .transportChanged, .recordingStarted, .previewFinished, .devicesChanged:
            break
        }
    }

    /// Stops other documents' playback when this one starts (one project plays at a time).
    private func claimOutput() {
        for d in AppController.shared.host?.allDocumentModels() ?? [] where d !== self && d.transport.state != .stopped {
            d.transport.stop()
        }
    }

    public func windowDidBecomeKey() { engine.refreshDevices() }

    public func windowWillClose() {}

    /// Before a window closes or the app quits: a recording in progress is stopped and its take is kept
    /// in the project (A-01), so the normal "save changes?" question covers it. Returns true when a take
    /// was stopped.
    @discardableResult
    public func prepareToClose() -> Bool {
        guard isRecording else { return false }
        stop()
        hints.show("Recording stopped and kept")
        return true
    }

    public func documentWillClose() {
        prepareToClose()
        pendingImport?.cancel()
        hud?.cancel?()
        transport.stop()
        stopPreview()
        engineTasks.forEach { $0.cancel() }
        renderBookkeeping.debounce?.cancel()
        renderTasks.values.forEach { $0.cancel() }
        renderBookkeeping.auSync?.cancel()
    }

    public struct SaveCheckpoint: Sendable {
        let revision: UInt64
        let journals: Set<URL>
    }

    public func saveCheckpoint() -> SaveCheckpoint {
        SaveCheckpoint(revision: editRevision, journals: Set(pendingJournals))
    }

    /// Only acknowledge the state that was actually written, retaining newer edits and takes.
    public func didSave(_ checkpoint: SaveCheckpoint) {
        isEdited = editRevision != checkpoint.revision
        for j in checkpoint.journals { try? FileManager.default.removeItem(at: j) }
        pendingJournals.removeAll { checkpoint.journals.contains($0) }
    }

    // MARK: State

    public var isPlaying: Bool { transport.state == .playing || transport.state == .recording || recorder.isRecording }
    public var isPaused: Bool { transport.state == .paused || (isPausedAtPlayhead && transport.state == .stopped) }
    public var isRecording: Bool { recorder.isRecording }
    public var isInputOpen: Bool { engine.isInputOpen }
    /// The playhead is always drawn, playing or not (§1.3).
    public var playheadVisibleWhenStopped: Bool { true }

    /// The live playhead: the engine's while playing, the stored playhead otherwise.
    public var playheadTime: Double {
        if transport.state != .stopped { return transport.time }
        if recorder.isRecording { return playheadPosition + recorder.recordedDuration }
        return playheadPosition
    }

    /// The state word for the LCD: STOPPED, PLAYING, PAUSED, RECORDING or COUNT-IN 3.
    public var transportStateWord: String {
        if let n = recorder.countdown { return "COUNT-IN \(n)" }
        if !isRecording, let w = timerStateWord { return w }
        if isRecording { return "RECORDING" }
        if transport.state == .playing { return "PLAYING" }
        if isPaused { return "PAUSED" }
        return "STOPPED"
    }

    public var engineLoad: (cpu: Double, disk: Double) {
        let l = engine.renderLoad
        return (l.average, 0)
    }

    public var listeningDescription: String {
        "Listening to \(engine.currentInputDevice?.name ?? "the input device")"
    }

    public var recordingElapsedText: String {
        let d = recorder.recordedDuration
        return String(format: "%d:%02d.%d", Int(d) / 60, Int(d) % 60, Int(d * 10) % 10)
    }

    public var recordDisabledReason: String? { recorder.unavailableReason }

    // MARK: Transport (UX rebuild §1.3)

    /// Moves the playhead. While playing, playback jumps there and continues. With no time selection the edit
    /// point follows it, so Split, Paste and Add Marker act at the playhead. The time selection is untouched.
    public func setPlayhead(_ t: Double, reveal: Bool = true) {
        let x = max(0, t)
        playheadPosition = x
        if transport.state == .playing || transport.state == .paused { transport.seek(to: x) }
        if selection.isCursor && abs(selection.start - x) > 1e-9 { store.selection.setCursor(x) }
        if reveal { timeline.reveal(x, page: true) }
    }

    /// Space and the Play key: play from the playhead; pressed again, pause where it is. While recording it
    /// stops the recording.
    public func togglePlayPause() {
        if recorder.isRecording { stop(); return }
        switch transport.state {
        case .playing: pause()
        case .recording: stop()
        case .paused: play()
        case .stopped:
            // Settings › Playback › "Space plays only the selection when there is one".
            if settings.prefs.playback.spacePlaysSelection && !selection.isCursor { playSelection() } else { play() }
        }
    }

    /// Kept for 1.1.1 scripts: the same as Play/Pause.
    public func togglePlayStop() { togglePlayPause() }

    /// The loop region that is in effect: the region, or the whole project when looping is on without one.
    var activeLoopRegion: TimeRange? {
        guard project.isLooping else { return nil }
        if let r = project.loopRegion, r.duration > 0.001 { return r }
        return project.duration > 0 ? TimeRange(0, project.duration) : nil
    }

    /// True when looping is on but playback starts outside the loop (the status line says "Loop is on").
    public var loopIsOnOutsidePlayhead: Bool {
        guard let r = activeLoopRegion else { return false }
        return playheadPosition < r.start - 1e-6 || playheadPosition >= r.end
    }

    /// Plays from the playhead. At the end of the project the next Play starts from the beginning. With
    /// looping on and the playhead inside the loop, it loops; outside the loop it plays from the playhead.
    public func play() {
        claimOutput()
        if transport.state != .stopped { transport.stop() }
        var start = playheadPosition
        if start >= project.duration - 0.005 { start = 0 }
        playheadPosition = start
        playbackStart = start
        playbackMode = .normal
        isPausedAtPlayhead = false
        if let loop = activeLoopRegion, start >= loop.start - 1e-6, start < loop.end {
            transport.play(from: start, looping: loop)
        } else {
            transport.play(from: start)
        }
    }

    /// Plays from `t` (ruler double-click).
    public func quickPlay(from t: Double) {
        setPlayhead(t, reveal: false)
        play()
    }

    /// ⇧Space: plays only the selection, then the playhead goes back to its start.
    public func playSelection() {
        guard !selection.isCursor else { return }
        claimOutput()
        if transport.state != .stopped { transport.stop() }
        let r = selection.range
        playbackStart = playheadPosition
        playbackMode = .selection(start: r.start)
        isPausedAtPlayhead = false
        transport.play(r)
    }

    /// Pause: playback stops and the playhead stays where it is; Play continues from there.
    public func pause() {
        guard transport.state == .playing else { return }
        let t = transport.time
        transport.stop()
        isPausedAtPlayhead = true
        setPlayhead(t, reveal: false)
    }

    /// Stops playback (the playhead stays where it is) or stops the recording and keeps the take.
    public func stop() {
        // Stop cancels a waiting timer, and a timed take stopped early drops its planned stop (S-07).
        if timerRecordTask != nil {
            let waiting = timerRecordStart != nil
            cancelTimerRecording()
            if waiting { return }
        }
        if recorder.isRecording {
            let r = recorder.stop()
            _ = engine.takeLastRecordingResult()
            commitRecording(r)
            return
        }
        guard transport.state != .stopped else { isPausedAtPlayhead = false; return }
        let t = transport.time
        transport.stop()
        isPausedAtPlayhead = false
        setPlayhead(t, reveal: false)
    }

    /// ⌥Space: stops and returns the playhead to where this playback started.
    public func stopAndGoBack() {
        if recorder.isRecording { stop(); return }
        let back = playbackStart ?? playheadPosition
        transport.stop()
        isPausedAtPlayhead = false
        setPlayhead(back, reveal: true)
    }

    /// Playback reached its end: Play Selection puts the playhead back at the selection's start; otherwise
    /// the playhead stays at the end (the next Play starts from the beginning).
    func playbackEnded() {
        isPausedAtPlayhead = false
        switch playbackMode {
        case let .selection(start): setPlayhead(start, reveal: false)
        case .normal: setPlayhead(project.duration, reveal: false)
        }
        playbackMode = .normal
    }

    /// Kept for the Audacity keymap (X): stop where the playhead is.
    public func stopAndSetCursor() { stop() }

    /// Scripts and the overview strip: move the playhead.
    public func seek(to t: Double) { setPlayhead(t) }

    public func skipToStart() { setPlayhead(0) }
    public func skipToEnd() { setPlayhead(project.duration) }

    /// Loop on: the loop region becomes the time selection if there is one; with none and no region the
    /// whole project loops. Loop off keeps the region for next time.
    public func toggleLooping() {
        let sel = selection
        store.updateWithoutUndo(marksDocument: false) { p in
            p.isLooping.toggle()
            if p.isLooping && !sel.isCursor { p.loopRegion = sel.range }
        }
        if project.isLooping { hints.show(loopIsOnOutsidePlayhead ? "Loop is on. Play starts at the playhead, outside the loop" : "Loop is on") }
    }

    public func playCutPreview() {
        guard !selection.isCursor else { play(); return }
        claimOutput()
        engine.playCutPreview(selection.range, before: settings.prefs.playback.cutPreviewBefore, after: settings.prefs.playback.cutPreviewAfter)
    }

    public func playAround(edge: AudioEngine.SelectionEdge, before: Bool) {
        claimOutput()
        engine.playAround(selection.range, edge: edge, before: before)
    }

    /// U / I keyboard scrubbing; each key repeat extends the scrub.
    public func keyboardScrub(direction: Int, fast: Bool = false) {
        claimOutput()
        engine.keyboardScrub(direction: direction, fast: fast)
        keyboardScrubEnd?.cancel()
        keyboardScrubEnd = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            self?.engine.endKeyboardScrub()
        }
    }

    /// ⌘M: label at the playback position (without stopping).
    public func addLabelAtPlayhead() { addLabel(at: playheadTime) }

    // MARK: Play at speed

    public var playbackSpeed: Double {
        get { engine.playbackSpeed }
        set { engine.playbackSpeed = min(max(newValue, 0.01), 3) }
    }

    /// Plays at speed. With pitch preservation the range is rendered through the time
    /// stretcher and played as a preview (the real-time path is varispeed).
    public func playAtSpeed(_ speed: Double, preservePitch: Bool, looping: Bool = false, cutPreview: Bool = false) {
        claimOutput()
        guard preservePitch && abs(speed - 1) > 0.001 else {
            engine.playbackSpeed = speed
            if cutPreview { playCutPreview() } else if looping, !selection.isCursor { engine.play(selection.range, looping: true) } else { play() }
            return
        }
        engine.playbackSpeed = 1
        let rate = project.sampleRate
        let range = selection.isCursor ? TimeRange(selection.start, min(project.duration, selection.start + 120)) : selection.range
        let renderer = MixdownRenderer(project: project, store: store.blocks, options: MixdownOptions(range: range), effectFactory: SoniqueEffects.factory)
        Task { @MainActor in
            do {
                let stretched = try await runWithProgress("Preparing play-at-speed") { _ in
                    let mix = try renderer.renderAll()
                    return TimeStretcher.render(mix, sampleRate: rate, timeRatio: 1 / speed, pitchRatio: 1, mode: .music)
                }
                engine.previewPlay(buffers: stretched, sampleRate: rate)
            } catch { present(error) }
        }
    }

    // MARK: Recording

    /// Where the next recording goes, one rule everywhere (§1.3): the armed tracks; else the single selected
    /// audio track; else the first audio track with no audio; else a new track (empty).
    var recordTargets: [Track] {
        let armed = project.audioTracks.filter { $0.isArmed && !$0.isLocked }
        if !armed.isEmpty { return armed }
        let selected = selectedAudioTracks.filter { !$0.isLocked }
        if selected.count == 1 { return selected }
        if let empty = project.audioTracks.first(where: { $0.clips.isEmpty && !$0.isLocked }) { return [empty] }
        return []
    }

    /// The record target's name for the LCD chip ("HOST"), or nil when the take will make a new track.
    public var recordTargetName: String? {
        let t = recordTargets
        guard !t.isEmpty else { return nil }
        return t.count == 1 ? t[0].name : "\(t.count) Tracks"
    }

    /// Makes `id` the record target: it is armed and every other track is not (the track header's REC chip
    /// and the LCD's record-target menu do the same thing).
    public func setRecordTarget(_ id: TrackID) {
        store.updateWithoutUndo(marksDocument: false) { p in
            for i in p.tracks.indices where p.tracks[i].kind == .audio { p.tracks[i].isArmed = p.tracks[i].id == id }
        }
    }

    func recordingOptions(newTrack: Bool, punch: Bool = false) -> RecordingOptions {
        let prefs = settings.prefs.recording
        var o = RecordingOptions()
        let targets = recordTargets
        if newTrack || targets.isEmpty {
            let n = newRecordingChannelCount
            let name: String
            if prefs.nameTracksWithDateTime {
                name = Date().formatted(date: .abbreviated, time: .shortened)
            } else {
                name = prefs.customTrackName.isEmpty ? "Recording \(project.audioTracks.count + 1)" : prefs.customTrackName
            }
            o.placement = .newTracks(at: playheadPosition)
            o.newTracks = [RecordingOptions.NewTrack(name: name, inputChannels: Array(0..<n))]
        } else {
            o.tracks = targets.map(\.id)
            o.placement = .at(playheadPosition)
            if punch {
                o.punch = RecordingOptions.PunchAndRoll(punchTime: playheadPosition, preRoll: prefs.preRoll, crossfade: prefs.crossfadeMilliseconds / 1000)
            }
        }
        o.leadIn = prefs.leadIn
        o.countInBeats = prefs.countdown ? 3 : 0
        if prefs.soundActivated { o.soundActivation = RecordingOptions.SoundActivation(thresholdDB: prefs.soundActivationLevelDB) }
        o.overdub = prefs.overdub
        return o
    }

    /// A mono microphone must not create a stereo take with an empty right channel.
    /// Existing tracks retain their explicit channel routing.
    var newRecordingChannelCount: Int {
        Self.recordingChannelCount(preferred: settings.prefs.audio.inputChannelCount,
                                   available: engine.currentInputDevice?.inputChannels)
    }

    static func recordingChannelCount(preferred: Int, available: Int?) -> Int {
        max(1, min(preferred, 2, max(available ?? 2, 1)))
    }

    public func record(newTrack: Bool = false, punch: Bool = false) {
        if recorder.isRecording { stop(); return }
        if let reason = recorder.unavailableReason {
            toast(reason, style: .warning)
            return
        }
        claimOutput()
        if transport.state != .stopped {
            let t = transport.time
            transport.stop()
            playheadPosition = t
        }
        isPausedAtPlayhead = false
        let options = recordingOptions(newTrack: newTrack, punch: punch)
        Task { @MainActor in
            do {
                try await recorder.start(options)
                startLiveRecordingRefresh()
            } catch RecordingError.microphoneDenied {
                showMicrophoneDenied()
            } catch {
                present(error)
            }
        }
    }

    public func toggleRecord() { record() }

    /// Home ▸ New Recording / File ▸ New Recording.
    /// Home ▸ New Recording (A-34): the new project opens with Audio Setup showing the input, its live level
    /// and one Start Recording key (Return), or the reason recording can't start.
    public func newRecording() {
        if let t = project.audioTracks.first, t.clips.isEmpty { setRecordTarget(t.id) }
        audioSetupOffersRecord = true
        showAudioSetup = true
    }

    /// Audio Setup's Start Recording key.
    public func startRecordingFromSetup() {
        showAudioSetup = false
        audioSetupOffersRecord = false
        record(newTrack: project.audioTracks.isEmpty)
    }

    /// The empty timeline's Record key: records at once into the first empty track or a new one.
    public func recordNow() {
        if let t = project.audioTracks.first, t.clips.isEmpty { setRecordTarget(t.id) }
        record(newTrack: project.audioTracks.isEmpty)
    }

    func commitRecording(_ r: RecordingResult) {
        guard !r.isEmpty else { return }
        if let j = r.recoveryJournal { pendingJournals.append(j) }
        // The take is kept and selected; the playhead is at its end (§1.3).
        let prefs = settings.prefs
        let newIDs = Set(r.newTracks.map(\.id))
        edit(CommandRegistry.title("transport.record")) { p, s in
            r.apply(to: &p)
            for i in p.tracks.indices where newIDs.contains(p.tracks[i].id) { prefs.applyNewTrackDefaults(to: &p.tracks[i]) }
            s.setRange(r.startTime, r.startTime + r.duration)
            s.trackIDs = Set(r.clips.map(\.trackID) + r.newTracks.map(\.id))
            s.clipIDs = []
            s.labelIDs = []
        }
        playheadPosition = r.startTime + r.duration
        let into = r.newTracks.first?.name ?? r.clips.first.flatMap { project.track(id: $0.trackID)?.name } ?? "the track"
        hints.show("Recorded \(Self.durationLabel(r.duration)) on \(into) · ⌘Z undoes")
        if !r.dropouts.isEmpty { banner(Banner("\(r.dropouts.count) dropouts were marked on the “Recording dropouts” track.", style: .warning)) }
    }

    private func startLiveRecordingRefresh() {
        engineTasks.append(Task { @MainActor [weak self] in
            while let self, self.recorder.isRecording || self.recorder.countdown != nil {
                self.timeline.redrawToken &+= 1
                try? await Task.sleep(for: .milliseconds(66))
            }
            self?.timeline.redrawToken &+= 1
        })
    }

    /// The in-progress takes for the canvas.
    public func liveRecordingClips() -> [LiveRecordingClip] {
        guard recorder.isRecording, let live = recorder.liveRecording() else { return [] }
        return live.takes.map { take in
            var clip = Clip(name: "Recording", start: live.sourceStart, sampleRate: live.sampleRate, channels: take.sequences)
            let skip = Int64(max(0, (live.recordStart - live.sourceStart) * live.sampleRate))
            clip.trimStart = min(skip, clip.sourceLength)
            clip.start = live.sourceStart + Double(clip.trimStart) / live.sampleRate
            return LiveRecordingClip(trackID: take.trackID, clip: clip, tail: take.pendingTail)
        }
    }

    public func toggleInputMonitoring() {
        let ids = (recordTargets.isEmpty ? project.audioTracks.prefix(1).map(\.id) : recordTargets.map(\.id))
        guard let first = ids.first else { return }
        let on = !(project.track(id: first)?.isMonitoring ?? false)
        Task { @MainActor in
            if on && !engine.microphoneAccess.isGranted {
                guard await engine.requestMicrophoneAccess() else { showMicrophoneDenied(); return }
            }
            for id in ids { setTrackFlag(id) { $0.isMonitoring = on } }
        }
    }

    public func toggleMonitor(_ id: TrackID) {
        let on = !(project.track(id: id)?.isMonitoring ?? false)
        Task { @MainActor in
            if on && !engine.microphoneAccess.isGranted {
                guard await engine.requestMicrophoneAccess() else { showMicrophoneDenied(); return }
            }
            setTrackFlag(id) { $0.isMonitoring = on }
        }
    }

    func showMicrophoneDenied() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Sonique Can't Use the Microphone")
        alert.informativeText = String(localized: "To record, open System Settings ▸ Privacy & Security ▸ Microphone and turn on Sonique. Nothing is ever recorded unless you press Record or turn on monitoring.")
        alert.addButton(withTitle: String(localized: "Open Microphone Settings"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        if alert.runModal() == .alertFirstButtonReturn { openMicrophoneSettings() }
    }

    func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
    }

    // MARK: Effect preview

    /// Audition and Apply share the same jobs and commit algorithm. Render the resulting project through
    /// its normal mixer, including clip envelopes, track effects, pan, and the master stage.
    func renderedEffectPreview(_ d: EffectDescriptor, parameters: EffectParameters, bypass: Bool,
                               rackTarget: RackTarget? = nil, rackEffectID: UUID? = nil) async throws -> [[Float]] {
        guard let range = effectRange else { throw EditError.nothingSelected }
        let jobs = bypass || rackTarget != nil ? [] : try effectJobs(d, parameters: parameters)
        let original = project, root = store.blocks.workingDirectory, saved = fileURL
        let previewLength = settings.prefs.playback.effectsPreviewLength
        let worker = Task.detached(priority: .userInitiated) {
            let blocks = try BlockStore.temporary()
            defer { try? FileManager.default.removeItem(at: blocks.workingDirectory) }
            blocks.addReadRoot(root)
            if let saved { blocks.addReadRoot(saved) }
            var result = original
            var delta = 0.0
            if let rackTarget {
                // Rack audition replaces the existing instance or adds the pending one at its real
                // position. Destructively processing it too would apply the same effect twice.
                func configure(_ chain: inout [EffectInstance]) {
                    if let rackEffectID, let i = chain.firstIndex(where: { $0.id == rackEffectID }) {
                        chain[i].parameters = parameters
                        if bypass { chain[i].isEnabled = false }
                    } else if !bypass {
                        chain.append(EffectInstance(effectID: d.id, parameters: parameters))
                    }
                }
                switch rackTarget {
                case let .track(id):
                    if let i = result.trackIndex(id: id) { configure(&result.tracks[i].effects) }
                case .master: configure(&result.masterEffects)
                }
            } else if !bypass {
                let outputs = try Self.renderEffectJobs(d, jobs: jobs, rate: original.sampleRate, store: blocks) { _ in }
                delta = try Self.applyEffectOutputs(outputs, to: &result).values.max() ?? 0
            }
            try Task.checkCancellation()
            let duration = min(max(range.duration + delta, 0), previewLength)
            let options = MixdownOptions(range: TimeRange(range.start, range.start + duration))
            let renderer = MixdownRenderer(project: result, store: blocks, options: options, effectFactory: SoniqueEffects.factory)
            var buffers = [[Float]](repeating: [], count: 2)
            try renderer.render { chunk in
                for c in buffers.indices { buffers[c].append(contentsOf: chunk[c]) }
            }
            return buffers
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    @discardableResult
    public func previewEffect(_ d: EffectDescriptor, parameters: EffectParameters, bypass: Bool,
                              rackTarget: RackTarget? = nil, rackEffectID: UUID? = nil) -> Bool {
        guard effectRange != nil, effectPreviewTrack != nil else { return false }
        let rate = project.sampleRate
        claimOutput()
        effectPreviewTask?.cancel()
        effectPreviewTask = Task { @MainActor in
            do {
                let buffers = try await renderedEffectPreview(d, parameters: parameters, bypass: bypass,
                                                              rackTarget: rackTarget, rackEffectID: rackEffectID)
                guard !Task.isCancelled else { return }
                engine.previewPlay(buffers: buffers, sampleRate: rate)
                effectPreviewTask = nil
            } catch {
                if !Task.isCancelled {
                    effectPreviewTask = nil
                    present(error)
                }
            }
        }
        return true
    }

    public func stopPreview() {
        effectPreviewTask?.cancel()
        effectPreviewTask = nil
        engine.stopPreview()
    }
}
