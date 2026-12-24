import AppKit
import SoniqueCore
import SoniqueDSP
import SoniqueRender

extension DocumentModel {
    /// Zoom anchor for every zoom control: the playhead when it is in view, else the centre (T-42).
    public var zoomAnchorX: Double {
        let t = playheadTime
        let x = timeline.x(for: t)
        return (x >= 0 && x <= timeline.visibleWidth) ? x : timeline.visibleWidth / 2
    }

    /// View ▸ Fit to Width.
    public func fitToWidth() {
        let d = max(project.duration, 1)
        timeline.zoom(to: TimeRange(0, d), margin: 0.02)
        timeline.scrollTime = 0
    }

    /// Keeps the heights tracks have now (auto heights included) and stops filling the timeline, so a
    /// track the user resizes by hand keeps its size and the others do not jump.
    public func freezeAutoTrackHeights() {
        guard project.viewState.autoTrackHeights else { return }
        let heights = timeline.laneHeights
        store.updateWithoutUndo(marksDocument: false) { p in
            for i in p.tracks.indices {
                if let h = heights[p.tracks[i].id], !p.tracks[i].isCollapsed { p.tracks[i].height = h }
            }
            p.viewState.autoTrackHeights = false
        }
    }

    /// Fills the timeline with the tracks again (View ▸ Fit Tracks to Window).
    public func restoreAutoTrackHeights() {
        store.updateWithoutUndo(marksDocument: false) { $0.viewState.autoTrackHeights = true }
    }

    /// View ▸ Fit to Height: shares the visible height between expanded tracks.
    public func fitToHeight() {
        let expanded = project.tracks.filter { !$0.isCollapsed }
        guard !expanded.isEmpty else { return }
        let available = max(timeline.visibleHeight - Double(project.tracks.count - expanded.count) * 36, 60)
        let h = max(available / Double(expanded.count), 48)
        store.updateWithoutUndo(marksDocument: false) { p in
            for i in p.tracks.indices where !p.tracks[i].isCollapsed { p.tracks[i].height = h }
            p.viewState.autoTrackHeights = false
        }
        timeline.verticalScroll = 0
    }

    /// Moves the cursor (or seeks while playing) by `delta` seconds.
    public func jumpCursor(by delta: Double) {
        if isPlaying {
            seek(to: max(0, playheadTime + delta))
        } else {
            moveCursor(to: max(0, selection.start + delta))
        }
    }

    /// File ▸ Advanced ▸ Clear Undo History… (was "Compact Project", C-01): asks first, then drops the undo
    /// history and deletes audio only the history used. The project's audio and edits stay as they are.
    public func clearUndoHistory() {
        guard store.canUndo || store.canRedo else {
            toast("There is no undo history to clear", style: .warning)
            return
        }
        let ok = confirm(UserConfirmation(
            title: "Clear this project's undo history?",
            message: "Your audio and edits stay as they are, but you will no longer be able to undo anything done so far.",
            action: "Clear History", destructive: true))
        guard ok else { return }
        // Finished and running clip renders may exist only in the history being cleared. Forget them first:
        // reusing one after its audio is deleted would leave the clip silent and the project unsaveable.
        forgetClipRenders()
        let freed = store.discardUndoHistory(keeping: 0)
        scheduleClipRenders()
        toast(String(format: "Undo history cleared · %.1f MB freed", Double(freed) / 1_048_576), style: .success)
    }

    /// Moves the spectral selection to the next higher/lower spectral peak of the selection.
    public func moveSpectralToPeak(higher: Bool) {
        guard let range = selection.spectralRange, let center = selection.centerHz,
              let track = project.tracks.first(where: { $0.kind == .audio && (selection.trackIDs.contains($0.id)) }),
              let clip = track.clip(at: selection.start) ?? track.clips.first(where: { $0.range.overlaps(selection.range) })
        else { return }
        let n = 8192
        let from = clip.sourceIndex(at: max(selection.start, clip.start))
        guard let samples = try? SequenceReader(store: store.blocks, sequence: clip.channels[0]).read(from: from, count: n) else { return }
        let fft = RealFFT(size: n)
        let window = WindowFunction.hann.make(size: n)
        var x = zip(samples, window).map { $0 * $1 }
        var power = [Float](repeating: 0, count: n / 2 + 1)
        x.withMutableBase { xp in power.withMutableBase { fft.powerSpectrum(xp, into: $0) } }
        let hzPerBin = clip.sampleRate / Double(n)
        let bandwidthRatio = range.upperBound / max(range.lowerBound, 1)
        var peaks = [(hz: Double, p: Float)]()
        for k in 2..<(power.count - 2) where power[k] > power[k - 1] && power[k] > power[k + 1] && power[k] > power[k - 2] && power[k] > power[k + 2] {
            peaks.append((Double(k) * hzPerBin, power[k]))
        }
        let candidates = peaks.filter { higher ? $0.hz > center * 1.02 : $0.hz < center / 1.02 }
        guard let target = (higher ? candidates.min { $0.hz < $1.hz } : candidates.max { $0.hz < $1.hz }) else { return }
        let half = sqrt(bandwidthRatio)
        select { _, s in
            s.lowHz = target.hz / half
            s.highHz = target.hz * half
        }
    }
}

extension DocumentModel {
    /// Changes the project rate. Existing clips keep their own rate and are converted on playback.
    public func setProjectRate(_ rate: Double) {
        guard rate != project.sampleRate else { return }
        edit("Change Project Rate") { p, _ in p.sampleRate = rate }
    }
}

extension DocumentModel {
    /// Home-screen / Quick Look thumbnail rendered on save (skipped when disabled in Settings).
    public func thumbnailPNG() -> Data? {
        guard project.duration > 0 else { return nil }
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return WaveformThumbnail.png(project: project, store: store.blocks, size: CGSize(width: 480, height: 300), isDark: dark)
    }
}
