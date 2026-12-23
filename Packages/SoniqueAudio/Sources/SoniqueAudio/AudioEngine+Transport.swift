import Foundation
import SoniqueCore

/// Transport: play variants, pause, stop, seek, scrub.
extension AudioEngine {
    @inline(__always) func sample(_ t: Double) -> Int64 { Int64((t * core.sampleRate).rounded()) }

    func start(_ plan: PlayPlan, speed: Double? = nil) {
        guard session == nil else { return }
        snapshots.flush()
        var cmd = EngineCommand(.play)
        cmd.plan = plan
        cmd.value = speed ?? playbackSpeed
        core.commands.push(cmd)
        if plan.count > 0, let snap = snapshots.currentSnapshot {
            prefetcher?.prefetch(snap, from: Double(plan[0].start) / core.sampleRate, seconds: Prefetcher.minimumHorizon)
        }
        setTransport(.playing)
        updateIdle()
        abandonIfSilent()
    }

    /// Reverts to stopped when no output device could be started (the notice explains why).
    func abandonIfSilent() {
        guard output?.isRunning != true else { return }
        core.commands.push(EngineCommand(.stop))
        setTransport(.stopped)
        updateIdle()
    }

    /// Plays from `time` (default: the cursor) to `end` (default: the end of the project,
    /// then stops automatically). With `looping`, repeats `[time, end)`.
    public func play(from time: Double? = nil, to end: Double? = nil, looping: Bool = false) {
        let s = time ?? cursor
        let e = end.map { sample($0) } ?? .max
        start(PlayPlan([PlaySegment(start: sample(s), end: e)], loop: looping && end != nil, stopAtProjectEnd: end == nil))
    }

    /// Loop playback that starts at `time` inside `range`: plays to the range's end once, then loops the
    /// whole range (the playhead stays where the person put it; UX rebuild §1.3).
    public func play(from time: Double, looping range: TimeRange) {
        guard !range.isEmpty else { return play(from: time) }
        let t = min(max(time, range.start), range.end)
        guard t > range.start + 1e-6 else { return play(range, looping: true) }
        var plan = PlayPlan([PlaySegment(start: sample(t), end: sample(range.end)), PlaySegment(start: sample(range.start), end: sample(range.end))],
                            loop: true, stopAtProjectEnd: false)
        plan.loopFrom = 1
        start(plan)
    }

    /// Plays a range once or looped (play selection, loop region).
    public func play(_ range: TimeRange, looping: Bool = false) {
        guard !range.isEmpty else { return play(from: range.start) }
        play(from: range.start, to: range.end, looping: looping)
    }

    /// Cut preview: plays `before` seconds up to the selection and `after` seconds after it,
    /// skipping the selection (what it would sound like cut).
    public func playCutPreview(_ selection: TimeRange, before: Double? = nil, after: Double? = nil) {
        let b = before ?? settings.cutPreviewBefore
        let a = after ?? settings.cutPreviewAfter
        let s0 = sample(max(selection.start - b, 0)), s1 = sample(selection.start)
        let e0 = sample(selection.end), e1 = sample(selection.end + a)
        start(PlayPlan([PlaySegment(start: s0, end: s1), PlaySegment(start: e0, end: e1)], loop: false, stopAtProjectEnd: false))
    }

    /// Selection edge for the "play before/after" commands.
    public enum SelectionEdge: Sendable { case start, end }

    /// Plays `playBeforeLength` seconds up to the edge (`before`), or `playAfterLength`
    /// seconds from it.
    public func playAround(_ selection: TimeRange, edge: SelectionEdge, before: Bool) {
        let t = edge == .start ? selection.start : selection.end
        if before {
            play(from: max(t - settings.playBeforeLength, 0), to: t)
        } else {
            play(from: t, to: t + settings.playAfterLength)
        }
    }

    public func pause() {
        guard transportState == .playing else { return }
        core.commands.push(EngineCommand(.pause))
        setTransport(.paused)
    }

    public func resume() {
        guard transportState == .paused else { return }
        core.commands.push(EngineCommand(.resume))
        setTransport(.playing)
    }

    public func togglePause() {
        if transportState == .paused { resume() } else { pause() }
    }

    /// Stops playback (or recording) and returns the playhead to the cursor.
    public func stop() {
        if session != nil {
            _ = stopRecording()
            return
        }
        guard transportState != .stopped else { return }
        core.commands.push(EngineCommand(.stop))
        setTransport(.stopped)
        updateIdle()
    }

    /// Stops and moves the cursor to where the playhead was ("X").
    @discardableResult
    public func stopAndSetCursor() -> Double {
        let t = playheadTime
        stop()
        cursor = t
        return t
    }

    /// Moves the playhead (while playing) or the cursor (while stopped).
    public func seek(to time: Double) {
        let t = max(time, 0)
        if transportState == .playing || transportState == .paused {
            var cmd = EngineCommand(.seek)
            cmd.sample = sample(t)
            core.commands.push(cmd)
        } else {
            cursor = t
        }
    }

    /// Short seek relative to the playhead or cursor.
    public func step(by seconds: Double) {
        seek(to: (transportState == .stopped ? cursor : playheadTime) + seconds)
    }

    // MARK: Scrubbing

    /// Starts scrubbing at `time`. In `.scrub` mode audio follows `updateScrub` velocities;
    /// in `.seek` mode it plays at normal speed and jumps to the pointer.
    public func beginScrub(at time: Double, mode: ScrubMode = .scrub, velocity: Double = 0) {
        guard session == nil else { return }
        snapshots.flush()
        var cmd = EngineCommand(.scrubStart)
        cmd.sample = sample(max(time, 0))
        cmd.value = mode == .seek ? 1 : velocity
        cmd.capture = mode == .seek
        core.commands.push(cmd)
        setTransport(.playing)
        updateIdle()
        abandonIfSilent()
    }

    /// Updates scrubbing from pointer movement: `velocity` in timeline seconds per second
    /// (negative plays backwards, clamped to ±4), `time` is the pointer position.
    public func updateScrub(velocity: Double, at time: Double) {
        var cmd = EngineCommand(.scrubUpdate)
        cmd.value = min(max(velocity, -4), 4)
        cmd.sample = sample(max(time, 0))
        core.commands.push(cmd)
    }

    public func endScrub() {
        guard transportState == .playing else { return }
        core.commands.push(EngineCommand(.scrubStop))
        cursor = playheadTime
        setTransport(.stopped)
        updateIdle()
    }

    /// Keyboard scrubbing (`,` / `.`; `fast` with ⇧): plays backwards or forwards while held.
    public func keyboardScrub(direction: Int, fast: Bool = false) {
        let speed = (fast ? settings.keyboardScrubFastSpeed : settings.keyboardScrubSpeed) * (direction < 0 ? -1 : 1)
        let from = transportState == .stopped ? cursor : playheadTime
        if transportState == .stopped {
            beginScrub(at: from, mode: .scrub, velocity: speed)
        } else {
            updateScrub(velocity: speed, at: from)
        }
    }

    /// Ends keyboard scrubbing (key released), leaving the cursor where it stopped.
    public func endKeyboardScrub() { endScrub() }
}
