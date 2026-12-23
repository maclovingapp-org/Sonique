import AppKit
import SoniqueCore

extension CommandRegistry {
    func registerSelectCommands() {
        let c = "Edit ▸ Select"
        doc("select.all", "Select All", c) { $0.selectAll() }
        doc("select.none", "Deselect", c) { $0.clearAudioSelection() }
        doc("select.allTracks", "Select in All Tracks", c) { d in d.select { SelectionOps.selectAllTracks($0, &$1) } }
        doc("select.syncGroup", "Select in Tracks Kept in Sync", c) { d in d.select { SelectionOps.selectSyncLockGroup($0, &$1) } }
        doc("select.leftAtPlayback", "Start Selection at Playhead", c) { d in let t = d.playheadTime; d.select { _, s in s.setRange(t, s.end) } }
        doc("select.rightAtPlayback", "End Selection at Playhead", c) { d in let t = d.playheadTime; d.select { _, s in s.setRange(s.start, t) } }
        doc("select.trackStartToCursor", "Select from Track Start to Playhead", c) { d in d.select { SelectionOps.selectTrackStartToCursor($0, &$1) } }
        doc("select.cursorToTrackEndSelect", "Select from Playhead to Track End", c) { d in d.select { SelectionOps.selectCursorToTrackEnd($0, &$1) } }
        doc("select.trackStartToEnd", "Select Whole Track", c) { d in d.select { SelectionOps.trackStartToEnd($0, &$1) } }
        doc("select.storeSelection", "Remember Selection", c) { $0.storeSelection() }
        doc("select.retrieveSelection", "Restore Remembered Selection", c, enabled: { $0.timeline.storedSelection != nil }) { $0.retrieveSelection() }
        doc("select.zeroCrossings", "Move Selection Edges to Zero Crossings", c) { $0.selectionToZeroCrossings() }
        doc("select.toggleSpectral", "Turn Frequency Selection On or Off", c) { d in
            if d.selection.hasSpectral {
                d.timeline.storedSpectral = (d.selection.lowHz, d.selection.highHz)
                d.select { _, s in s.clearSpectral() }
            } else if let (lo, hi) = d.timeline.storedSpectral {
                d.select { _, s in s.lowHz = lo; s.highHz = hi }
            }
        }
        doc("select.spectralHigherPeak", "Next Higher Peak Frequency", c, enabled: { $0.selection.hasSpectral }) { $0.moveSpectralToPeak(higher: true) }
        doc("select.spectralLowerPeak", "Next Lower Peak Frequency", c, enabled: { $0.selection.hasSpectral }) { $0.moveSpectralToPeak(higher: false) }
        doc("select.clipUnderCursor", "Select Clip at Playhead", c) { d in
            guard let tid = d.selection.trackIDs.first else { return }
            let t = d.selection.start
            d.select { SelectionOps.selectClip($0, &$1, trackID: tid, at: t) }
        }
        doc("select.cursorToSelectionStart", "Playhead to Selection Start", c) { d in d.moveCursor(to: d.selection.start) }
        doc("select.cursorToSelectionEnd", "Playhead to Selection End", c) { d in d.moveCursor(to: d.selection.end) }
        doc("select.cursorToTrackStart", "Playhead to Track Start", c) { d in d.select { SelectionOps.moveCursorToTrackStart($0, &$1) } }
        doc("select.cursorToTrackEnd", "Playhead to Track End", c) { d in d.select { SelectionOps.moveCursorToTrackEnd($0, &$1) } }
        doc("select.storeCursor", "Remember Playhead Position", c) { d in d.timeline.storedCursor = d.isPlaying ? d.playheadTime : d.selection.start }
        doc("select.cursorToStored", "Playhead to Remembered Position", c, enabled: { $0.timeline.storedCursor != nil }) { d in
            if let t = d.timeline.storedCursor { d.moveCursor(to: t) }
        }
        doc("select.prevClipBoundary", "Previous Clip Edge", c) { $0.jumpToNextClipBoundary(forward: false) }
        doc("select.nextClipBoundary", "Next Clip Edge", c) { $0.jumpToNextClipBoundary(forward: true) }
        doc("select.prevLabel", "Previous Marker", c) { $0.selectNextLabel(forward: false) }
        doc("select.nextLabel", "Next Marker", c) { $0.selectNextLabel(forward: true) }
        doc("select.cursorShortLeft", "Jump Back a Little", c) { $0.jumpCursor(by: -$0.settings.prefs.playback.seekShort) }
        doc("select.cursorShortRight", "Jump Ahead a Little", c) { $0.jumpCursor(by: $0.settings.prefs.playback.seekShort) }
        doc("select.cursorLongLeft", "Jump Back Further", c) { $0.jumpCursor(by: -$0.settings.prefs.playback.seekLong) }
        doc("select.cursorLongRight", "Jump Ahead Further", c) { $0.jumpCursor(by: $0.settings.prefs.playback.seekLong) }
    }
}
