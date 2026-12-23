import AppKit
import SoniqueAudio
import SoniqueCore

extension CommandRegistry {
    func registerTransportCommands() {
        let c = "Playback"
        doc("transport.playStop", "Play/Pause", c, image: "playpause", enabled: { $0.hasAudioContent || $0.isRecording }, reason: { _ in "Add audio or press Record to begin" }) { $0.togglePlayPause() }
        doc("transport.playSelection", "Play Selection", c, image: "play.square", enabled: { !$0.selection.isCursor }, reason: { _ in "Choose Range and drag across the audio first" }) { $0.playSelection() }
        doc("transport.stopGoBack", "Stop and Go Back", c, image: "gobackward", enabled: { $0.isPlaying || $0.isPaused }, reason: { _ in "Nothing is playing" }) { $0.stopAndGoBack() }
        doc("transport.playStopSetCursor", "Play/Stop and Set Playhead", c) { d in
            if d.isPlaying { d.stop() } else { d.play() }
        }
        doc("transport.stop", "Stop", c, image: "stop", enabled: { $0.transport.state != .stopped }) { $0.stop() }
        doc("transport.pause", "Pause", c, image: "pause", enabled: { $0.isPaused || ($0.isPlaying && !$0.isRecording) }) { d in if d.isPaused { d.play() } else { d.pause() } }
        doc("transport.record", "Record", c, image: "record.circle") { $0.record() }
        doc("transport.recordNewTrack", "Record on a New Track", c, image: "record.circle.fill") { $0.record(newTrack: true) }
        doc("transport.punchAndRoll", "Punch In Recording", c, enabled: { !$0.selectedAudioTracks.isEmpty }) { $0.record(punch: true) }
        doc("transport.timerRecord", "Timed Recording…", c, image: "timer") { $0.sheet = .timerRecord }
        doc("transport.loop", "Loop", c, image: "repeat", checked: { $0.project.isLooping }) { $0.toggleLooping() }
        doc("transport.setLoopToSelection", "Loop Selection", c, enabled: { $0.hasSelection }, reason: { _ in "Choose Range and drag across the audio first" }) { d in
            let r = d.selection.range
            d.store.updateWithoutUndo { $0.loopRegion = r; $0.isLooping = true }
        }
        doc("transport.clearLoop", "Clear Loop", c, enabled: { $0.project.loopRegion != nil }) { d in d.store.updateWithoutUndo { $0.loopRegion = nil; $0.isLooping = false } }
        doc("transport.skipStart", "Go to Start", c, image: "backward.end") { $0.skipToStart() }
        doc("transport.skipEnd", "Go to End", c, image: "forward.end") { $0.skipToEnd() }
        doc("transport.cutPreview", "Preview Without Selection", c) { $0.playCutPreview() }
        doc("transport.playBeforeStart", "Play Before Selection Start", c) { $0.playAround(edge: .start, before: true) }
        doc("transport.playAfterStart", "Play After Selection Start", c) { $0.playAround(edge: .start, before: false) }
        doc("transport.playBeforeEnd", "Play Before Selection End", c) { $0.playAround(edge: .end, before: true) }
        doc("transport.playAfterEnd", "Play After Selection End", c) { $0.playAround(edge: .end, before: false) }
        doc("transport.playBeforeAfterStart", "Play Before and After Selection Start", c) { d in
            let t = d.selection.start, l = d.settings.prefs.playback.playBeforeAfter
            d.engine.play(TimeRange(max(0, t - l), t + l))
        }
        doc("transport.playBeforeAfterEnd", "Play Before and After Selection End", c) { d in
            let t = d.selection.end, l = d.settings.prefs.playback.playBeforeAfter
            d.engine.play(TimeRange(max(0, t - l), t + l))
        }
        doc("transport.scrubBackward", "Scrub Backward", c) { $0.keyboardScrub(direction: -1) }
        doc("transport.scrubForward", "Scrub Forward", c) { $0.keyboardScrub(direction: 1) }
        doc("transport.playAtSpeed", "Play at Speed", c, image: "gauge.with.needle") { d in d.playAtSpeed(d.playSpeedSetting, preservePitch: d.settings.prefs.playback.playAtSpeedPreservesPitch) }
        doc("transport.playAtSpeedLooped", "Play at Speed Looped", c) { d in d.playAtSpeed(d.playSpeedSetting, preservePitch: d.settings.prefs.playback.playAtSpeedPreservesPitch, looping: true) }
        doc("transport.playAtSpeedCutPreview", "Play at Speed Cut Preview", c) { d in d.playAtSpeed(d.playSpeedSetting, preservePitch: d.settings.prefs.playback.playAtSpeedPreservesPitch, cutPreview: true) }
        doc("transport.speedUp", "Increase Playback Speed", c) { d in d.playSpeedSetting = min(3, d.playSpeedSetting * 1.1) }
        doc("transport.speedDown", "Decrease Playback Speed", c) { d in d.playSpeedSetting = max(0.01, d.playSpeedSetting / 1.1) }
        doc("transport.monitor", "Hear Myself While Recording", c, image: "headphones", checked: { $0.project.audioTracks.contains(where: \.isMonitoring) }) { $0.toggleInputMonitoring() }
        doc("transport.measureLatency", "Measure Latency…", c) { $0.sheet = .latency }
        doc("transport.rescanDevices", "Rescan Audio Devices", c) { $0.engine.refreshDevices() }
        app("transport.audioSetup", "Audio Setup…", c, image: "mic") { ctx in
            if let d = ctx.document { d.showAudioSetup = true } else { ctx.app.host?.showSettings(pane: .audioSetup) }
        }
        let toggles: [(String, String, WritableKeyPath<Preferences, Bool>)] = [
            // The same words as Settings › Recording and Audio Setup (A-08).
            ("transport.overdub", "Play Other Tracks While Recording", \.recording.overdub),
            ("transport.playthrough", "Hear the Input While Recording", \.recording.softwarePlaythrough),
            ("transport.soundActivated", "Start Recording When There Is Sound", \.recording.soundActivated),
            ("transport.metronome", "Click While Recording", \.recording.metronome),
            ("transport.countdown", "Count In Before Recording", \.recording.countdown),
            ("transport.pinnedHead", "Keep Playhead Centered (Alias)", \.playback.pinnedPlayhead),
        ]
        for (id, title, kp) in toggles {
            app(CommandID(id), title, "Playback ▸ Recording Options", checked: { $0.app.settings.prefs[keyPath: kp] }) { $0.app.settings.prefs[keyPath: kp].toggle() }
        }
        // Arrow keys: seek while playing, move/extend the cursor when stopped.
        doc("nav.left", "Move Playhead Left", "Playback ▸ Navigation") { $0.navigate(direction: -1, extend: false) }
        doc("nav.right", "Move Playhead Right", "Playback ▸ Navigation") { $0.navigate(direction: 1, extend: false) }
        doc("nav.shiftLeft", "Change Selection Left", "Playback ▸ Navigation") { $0.navigate(direction: -1, extend: true) }
        doc("nav.shiftRight", "Change Selection Right", "Playback ▸ Navigation") { $0.navigate(direction: 1, extend: true) }
        doc("nav.up", "Select Previous Track", "Playback ▸ Navigation") { $0.focusTrack(offset: -1) }
        doc("nav.down", "Select Next Track", "Playback ▸ Navigation") { $0.focusTrack(offset: 1) }
    }
}

extension DocumentModel {
    /// Play-at-speed setting (the Play at Speed strip).
    public var playSpeedSetting: Double {
        get { (extensions["playSpeed"] as? SpeedBox)?.value ?? 1 }
        set {
            let b = (extensions["playSpeed"] as? SpeedBox) ?? SpeedBox()
            b.value = min(max(newValue, 0.01), 3)
            extensions["playSpeed"] = b
            timeline.redrawToken &+= 1
            if engine.transportState == .playing { engine.playbackSpeed = b.value }
        }
    }

    /// ← / →: move the playhead a small step (seek while playing). ⇧← / ⇧→: grow or shrink the time selection
    /// from its active edge, as in text editing (T-49).
    func navigate(direction: Double, extend: Bool) {
        let prefs = settings.prefs.playback
        if transport.state != .stopped && !extend {
            transport.seek(to: max(0, playheadTime + direction * prefs.seekShort))
            return
        }
        let step = max(timeline.visibleDuration / 200, 1 / project.sampleRate)
        if extend {
            var s = selection
            if s.isCursor {
                activeSelectionEdgeIsStart = direction < 0
                s.setRange(playheadPosition, playheadPosition)
            }
            if activeSelectionEdgeIsStart {
                let newStart = max(0, s.start + direction * step)
                if newStart > s.end { activeSelectionEdgeIsStart = false; s.setRange(s.end, newStart) } else { s.setRange(newStart, s.end) }
            } else {
                let newEnd = max(0, s.end + direction * step)
                if newEnd < s.start { activeSelectionEdgeIsStart = true; s.setRange(newEnd, s.start) } else { s.setRange(s.start, newEnd) }
            }
            s.clipIDs = []
            s.labelIDs = []
            if s.trackIDs.isEmpty, let first = project.audioTracks.first { s.trackIDs = [first.id] }
            selection = s
            timeline.reveal(activeSelectionEdgeIsStart ? s.start : s.end, page: true)
            return
        }
        setPlayhead(playheadPosition + direction * step)
    }

    func focusTrack(offset: Int) {
        let tracks = project.tracks
        guard !tracks.isEmpty else { return }
        let current = tracks.firstIndex { selection.trackIDs.contains($0.id) } ?? (offset > 0 ? -1 : tracks.count)
        let next = min(max(current + offset, 0), tracks.count - 1)
        let id = tracks[next].id
        select { _, s in s.trackIDs = [id] }
        trackArea?.reveal(track: id)
    }
}

final class SpeedBox {
    var value: Double = 1
}
