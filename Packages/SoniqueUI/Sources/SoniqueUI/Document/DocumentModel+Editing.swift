import AppKit
import SoniqueCore

extension DocumentModel {
    // MARK: Clipboard

    public var hasSelection: Bool { !selection.isCursor }
    public var hasAudioTracks: Bool { !project.audioTracks.isEmpty }
    public var canPaste: Bool { ClipboardService.shared.content != nil || NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) }

    /// What Delete, Cut, Copy and Duplicate act on: the object selection if there is one, else the time
    /// selection (UX rebuild §1.5; T-01, T-02).
    public enum EditTarget: Equatable { case clips(Set<ClipID>), labels(Set<LabelID>), time, nothing }

    public var editTarget: EditTarget {
        if !selection.clipIDs.isEmpty { return .clips(selection.clipIDs) }
        if !selection.labelIDs.isEmpty { return .labels(selection.labelIDs) }
        return selection.isCursor ? .nothing : .time
    }

    public func copy() {
        do {
            let c: Clipboard
            switch editTarget {
            case let .clips(ids): c = try Edit.copyClips(project, ids: ids, storeDirectory: store.blocks.workingDirectory)
            case let .labels(ids): c = try Edit.copyLabels(project, ids: ids)
            case .time, .nothing: c = try Edit.copy(project, selection, behavior: behavior, storeDirectory: store.blocks.workingDirectory)
            }
            try ClipboardService.shared.set(c, from: store.blocks)
        } catch { present(error) }
    }

    public func cut() {
        do {
            switch editTarget {
            case let .clips(ids):
                let c = try Edit.copyClips(project, ids: ids, storeDirectory: store.blocks.workingDirectory)
                guard reportLockedObjects(clips: ids) else { return }
                try ClipboardService.shared.set(c, from: store.blocks)
                edit("Cut") { p, s in Edit.deleteClips(&p, ids: ids); s.clipIDs = [] }
            case let .labels(ids):
                let c = try Edit.copyLabels(project, ids: ids)
                try ClipboardService.shared.set(c, from: store.blocks)
                edit("Cut") { p, s in Edit.deleteLabels(&p, ids: ids); s.labelIDs = [] }
            case .time, .nothing:
                if let r = lockedSelectionReason { toast(r, style: .warning); return }
                edit(CommandRegistry.title("edit.cut")) { p, s in
                    let c = try Edit.cut(&p, &s, behavior: behavior, storeDirectory: store.blocks.workingDirectory)
                    try ClipboardService.shared.set(c, from: store.blocks)
                }
            }
        } catch { present(error) }
    }

    /// Says so and returns false when none of the selected clips can be changed (all locked).
    @discardableResult
    func reportLockedObjects(clips ids: Set<ClipID>) -> Bool {
        guard Edit.editableClipIDs(project, ids).isEmpty else { return true }
        toast(ids.count == 1 ? "That clip is locked. Unlock it from its menu first." : "Those clips are locked. Unlock them first.", style: .warning)
        return false
    }

    public func splitCut() {
        edit("Split Cut") { p, s in
            let c = try Edit.splitCut(&p, &s, behavior: behavior, storeDirectory: store.blocks.workingDirectory)
            try ClipboardService.shared.set(c, from: store.blocks)
        }
    }

    /// Makes clipboard blocks available in this document's store (cross-document paste).
    func adoptClipboardBlocks(_ c: Clipboard) throws {
        guard let src = ClipboardService.shared.sourceStore, src !== store.blocks else { return }
        let missing = c.blockIDs.filter { !store.blocks.contains($0) }
        guard !missing.isEmpty else { return }
        try src.export(Set(missing), toPackage: store.blocks.workingDirectory)
    }

    public func paste() {
        if let c = ClipboardService.shared.content, !ClipboardService.shared.isStale {
            do { try adoptClipboardBlocks(c) } catch { present(error); return }
            edit("Paste") { p, s in try Edit.paste(&p, &s, clipboard: c, behavior: behavior) }
        } else if let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            importFiles(urls, at: selection.start, intoSelectedTrack: true)
        } else if let c = ClipboardService.shared.content {
            do { try adoptClipboardBlocks(c) } catch { present(error); return }
            edit("Paste") { p, s in try Edit.paste(&p, &s, clipboard: c, behavior: behavior) }
        }
    }

    public func pasteNew() {
        guard let c = ClipboardService.shared.content else { return }
        do { try adoptClipboardBlocks(c) } catch { present(error); return }
        edit("Paste New") { p, s in try Edit.pasteNew(&p, &s, clipboard: c) }
    }

    public func insertPreservingSync() {
        guard let c = ClipboardService.shared.content else { return }
        do { try adoptClipboardBlocks(c) } catch { present(error); return }
        edit("Insert and Preserve Sync") { p, s in try Edit.insertPreservingSync(&p, &s, clipboard: c, behavior: behavior) }
    }

    // MARK: Remove special

    public func deleteSelection() {
        switch editTarget {
        case let .labels(ids):
            edit("Delete") { p, s in
                Edit.deleteLabels(&p, ids: ids)
                s.labelIDs = []
            }
        case .clips:
            deleteSelectedClips()
        case .time, .nothing:
            deleteTimeRange()
        }
    }

    /// The tracks the time selection is on (all tracks when none is selected and that is allowed).
    var timeSelectionTracks: [Track] {
        let ids = selection.trackIDs
        if ids.isEmpty && behavior.selectAllIfNoneSelected { return project.tracks.filter { $0.kind != .time } }
        return project.tracks.filter { ids.contains($0.id) }
    }

    /// Why a time-range edit can't change anything because of locks, or nil (T-10).
    var lockedSelectionReason: String? {
        let tracks = timeSelectionTracks
        guard !tracks.isEmpty, tracks.allSatisfy(\.isLocked) else { return nil }
        return tracks.count == 1 ? "\(tracks[0].name) is locked. Unlock it from its … menu." : "These tracks are locked. Unlock them from their … menus."
    }

    /// Delete on a time selection: removes the stretch of time and says what moved (§1.6). A blocked edit
    /// keeps the selection, records no undo step and says why.
    func deleteTimeRange() {
        if let reason = lockedSelectionReason { toast(reason, style: .warning); return }
        let length = selection.duration
        let affected = Edit.affectedTracks(project, selection, behavior)
        let all = project.tracks.filter { $0.kind != .time && !$0.isLocked }.count
        guard edit(CommandRegistry.title("edit.delete"), { p, s in try Edit.delete(&p, &s, behavior: behavior) }) else { return }
        let len = Self.durationLabel(length)
        let message: String
        if affected.count >= all && all > 1 {
            message = "Deleted \(len) from all tracks · ⌘Z undoes"
        } else if affected.count == 1, project.tracks.indices.contains(affected[0]) {
            message = "Deleted \(len) from \(project.tracks[affected[0]].name). Other tracks did not move · ⌘Z undoes"
        } else {
            message = "Deleted \(len) from \(affected.count) tracks. Other tracks did not move · ⌘Z undoes"
        }
        hints.show(message)
    }

    public func deleteSelectedClips() {
        let ids = selection.clipIDs
        guard reportLockedObjects(clips: ids) else { return }
        edit("Delete") { p, s in
            Edit.deleteClips(&p, ids: ids)
            s.clipIDs = []
        }
    }

    public func splitDelete() {
        if let r = lockedSelectionReason { toast(r, style: .warning); return }
        if edit(CommandRegistry.title("edit.splitDelete"), { p, s in try Edit.splitDelete(&p, &s, behavior: behavior) }) {
            hints.show("Deleted and left the gap. Nothing moved · ⌘Z undoes")
        }
    }

    public func silenceSelection() {
        if let r = lockedSelectionReason { toast(r, style: .warning); return }
        let len = Self.durationLabel(selection.duration)
        if edit(CommandRegistry.title("edit.silence"), { p, s in try Edit.silence(&p, s, behavior: behavior) }) {
            hints.show("Silenced \(len). Nothing moved · ⌘Z undoes")
        }
    }

    public func trimToSelection() {
        if let r = lockedSelectionReason { toast(r, style: .warning); return }
        if edit(CommandRegistry.title("edit.trim"), { p, s in try Edit.trimToSelection(&p, s, behavior: behavior) }) {
            hints.show("Trimmed to the selection · ⌘Z undoes")
        }
    }

    public func rippleDeleteAllTracks() {
        let len = Self.durationLabel(selection.duration)
        if edit(CommandRegistry.title("edit.rippleDelete"), { p, s in try Edit.rippleDeleteAllTracks(&p, &s) }) {
            hints.show("Deleted \(len) from all tracks · ⌘Z undoes")
        }
    }
    public func duplicateSelection() {
        switch editTarget {
        case let .clips(ids):
            guard reportLockedObjects(clips: ids) else { return }
            let push = behavior.pasteInserts
            edit("Duplicate") { p, s in s.clipIDs = Edit.duplicateClips(&p, ids: ids, pushLater: push) }
        case .labels:
            toast("Copy and paste markers to duplicate them.", style: .warning)
        case .time, .nothing:
            edit("Duplicate") { p, s in try Edit.duplicate(&p, &s, behavior: behavior) }
        }
    }

    // MARK: Clip boundaries

    public func split() {
        if let r = lockedSelectionReason { toast(r, style: .warning); return }
        let at = selection.isCursor ? playheadTime : selection.start
        if edit(CommandRegistry.title("edit.split"), { p, s in Edit.split(&p, s, behavior: behavior) }) {
            let where_ = timeline.timeFormat.format(at, context: timeContext)
            hints.show(selection.isCursor ? "Split at \(where_) · ⌘Z undoes" : "Split at both edges of the selection · ⌘Z undoes")
        }
    }
    public func splitNew() { edit(CommandRegistry.title("edit.splitNew")) { p, s in try Edit.splitNew(&p, &s, behavior: behavior) } }
    public func join() { edit(CommandRegistry.title("edit.join")) { p, s in try Edit.join(&p, s, behavior: behavior) } }

    /// Edit ▸ Split at Silences / Remove Silences (S-26): scans off the main thread behind the progress
    /// capsule, then applies the result as one step and says how many it found.
    @discardableResult
    public func splitAtSilences(thresholdDB: Double, minDuration: Double, detach: Bool) -> Task<Void, Never> {
        let store = self.store.blocks
        let before = project
        let sel = selection
        let behavior = self.behavior
        return Task { @MainActor in
            do {
                let after = try await runWithProgress(detach ? "Removing silences" : "Finding silences") { _ -> Project in
                    var p = before
                    Edit.splitAtSilences(&p, sel, store: store, thresholdDB: thresholdDB, minDuration: minDuration, detach: detach, behavior: behavior)
                    return p
                }
                let found = after.tracks.map(\.clips.count).reduce(0, +) - before.tracks.map(\.clips.count).reduce(0, +)
                guard after.tracks != before.tracks else {
                    toast("No silences found. Try a higher level or a shorter time.", style: .warning)
                    return
                }
                guard project.tracks == before.tracks else {
                    toast("The project changed while it was scanned. Try again.", style: .warning)
                    return
                }
                edit(detach ? "Remove Silences" : "Split at Silences") { p, _ in p.tracks = after.tracks }
                hints.show(detach ? "Removed silences · \(max(found, 0) + 1) clips left" : "Split at \(found) \(found == 1 ? "silence" : "silences") · ⌘Z undoes")
            } catch is CancellationError {
                hints.show("Canceled.")
            } catch is TaskBusyError {
                toast("Wait for the current task to finish, or cancel it.", style: .warning)
            } catch { present(error) }
        }
    }

    // MARK: Clips

    public func moveSelectedClips(by delta: Double) {
        let ids = Edit.expandGroups(project, ids: selection.clipIDs)
        guard !ids.isEmpty else { return }
        edit("Move Clip", coalesce: true) { p, s in
            Edit.moveClips(&p, ids: ids, by: delta)
            if !s.isCursor { s.setRange(s.start + delta, s.end + delta) }
        }
    }

    /// Changes one clip. Sliders pass `coalesce` so one drag is one undo step (P-11).
    public func updateClip(_ id: ClipID, name: String, coalesce: Bool = false, _ body: @escaping (inout Clip) -> Void) {
        edit(name, coalesce: coalesce) { p, _ in Edit.updateClip(&p, id: id, body) }
    }

    public func groupSelectedClips() { let ids = selection.clipIDs; edit("Group Clips") { p, _ in Edit.group(&p, ids: ids) } }
    public func ungroupSelectedClips() { let ids = selection.clipIDs; edit("Ungroup Clips") { p, _ in Edit.ungroup(&p, ids: ids) } }

    // MARK: Labels

    /// Add Marker (M): a range marker over the time selection, else a marker at the playhead.
    public func addMarker() {
        if selection.isCursor { addLabel(at: playheadTime) } else { addLabelAtSelection() }
    }

    public func addLabelAtSelection() {
        let sel = selection
        edit("Add Marker") { p, s in
            editingLabelID = Edit.addLabel(&p, &s, start: sel.start, end: sel.isCursor ? nil : sel.end)
        }
    }

    /// ⌘M: label at the playback position without stopping.
    public func addLabel(at time: Double, text: String = "") {
        edit("Add Marker") { p, s in
            editingLabelID = Edit.addLabel(&p, &s, start: time, text: text)
        }
    }

    public func pasteTextToNewLabel() {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        let sel = selection
        edit("Paste Text as New Marker") { p, s in
            _ = Edit.addLabel(&p, &s, start: sel.start, end: sel.isCursor ? nil : sel.end, text: text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    public func renameLabel(_ id: LabelID, _ text: String) {
        edit("Rename Marker", coalesce: true) { p, _ in Edit.updateLabel(&p, id: id) { $0.text = text } }
    }

    public func labeledAudio(_ op: Edit.LabeledAudioOperation) {
        edit(op.markedTitle) { p, s in
            if let c = try Edit.labeledAudio(&p, &s, op: op, behavior: behavior) {
                try ClipboardService.shared.set(c, from: store.blocks)
            }
        }
    }

    // MARK: Tracks

    public var selectedTrackIDs: Set<TrackID> { selection.trackIDs }
    public var selectedAudioTracks: [Track] { project.tracks.filter { $0.kind == .audio && selection.trackIDs.contains($0.id) } }

    public func addTrack(_ kind: TrackKind, channels: Int = 1) {
        let name: String
        switch kind {
        case .audio: name = channels == 2 ? "New Stereo Track" : "New Mono Track"
        case .label: name = "New Marker Track"
        case .time: name = "New Time Track"
        }
        edit(name) { p, s in
            let id = Edit.addTrack(&p, &s, kind: kind, channels: channels)
            if let i = p.trackIndex(id: id) { settings.prefs.applyNewTrackDefaults(to: &p.tracks[i]) }
        }
    }

    public func removeSelectedTracks() {
        let ids = selection.trackIDs
        guard !ids.isEmpty else { return }
        edit(ids.count == 1 ? "Remove Track" : "Remove Tracks") { p, s in
            Edit.removeTracks(&p, ids: ids)
            s.trackIDs = []
        }
    }

    /// Why these tracks can't be removed, or nil (T-33).
    public func removeTracksUnavailableReason(_ ids: Set<TrackID>) -> String? {
        let tracks = project.tracks.filter { ids.contains($0.id) }
        guard !tracks.isEmpty else { return "Select a track first" }
        if let t = tracks.first(where: { $0.isLocked }) { return "\(t.name) is locked. Unlock it from its … menu first." }
        if let t = tracks.first(where: { $0.clips.contains(where: \.isLocked) }) { return "\(t.name) has a locked clip. Unlock it first." }
        return nil
    }

    /// Remove Track…: one rule for the Tracks menu, the track's … menu and scripts (C-27, T-26). Asks when a
    /// track has audio or markers (unless Settings turns the question off); a locked track is never
    /// removed and the status line says why.
    public func removeTracks(_ ids: Set<TrackID>) {
        if let reason = removeTracksUnavailableReason(ids) {
            toast(reason, style: .warning)
            return
        }
        let tracks = project.tracks.filter { ids.contains($0.id) }
        let hasContent = tracks.contains { !$0.clips.isEmpty || !$0.labels.isEmpty }
        let name = tracks.count == 1 ? "“\(tracks[0].name)”" : "\(tracks.count) tracks"
        if hasContent && settings.prefs.behaviors.confirmTrackRemoval {
            let ok = confirm(UserConfirmation(
                title: "Remove \(name)?",
                message: tracks.count == 1 ? "Its audio and markers are removed with it. You can undo this." : "Their audio and markers are removed with them. You can undo this.",
                action: "Remove", destructive: true))
            guard ok else { return }
        }
        edit(tracks.count == 1 ? "Remove Track" : "Remove Tracks") { p, s in
            Edit.removeTracks(&p, ids: ids)
            s.trackIDs.subtract(ids)
        }
        hints.show("Removed \(name) · ⌘Z undoes")
    }

    public func removeTrack(_ id: TrackID) {
        edit("Remove Track") { p, s in
            Edit.removeTracks(&p, ids: [id])
            s.trackIDs.remove(id)
        }
    }

    /// Header drag: puts track `id` just before `target` (one undo step).
    public func moveTrack(_ id: TrackID, before target: TrackID) {
        guard let to = project.trackIndex(id: target), let from = project.trackIndex(id: id) else { return }
        edit("Move Track") { p, _ in Edit.moveTrack(&p, id: id, to: from < to ? to - 1 : to) }
    }

    public func duplicateSelectedTracks() { let ids = selection.trackIDs; edit("Duplicate Track") { p, _ in Edit.duplicateTracks(&p, ids: ids) } }

    public func moveSelectedTracks(_ m: Edit.TrackMove) {
        let ids = selection.trackIDs
        edit("Move Track") { p, _ in Edit.moveTracks(&p, ids: ids, m) }
    }

    public func updateTrack(_ id: TrackID, name: String, coalesce: Bool = false, _ body: @escaping (inout Track) -> Void) {
        edit(name, coalesce: coalesce) { p, _ in
            guard let i = p.trackIndex(id: id) else { return }
            body(&p.tracks[i])
        }
    }

    /// Mute/solo/arm/monitor/collapse — not undoable.
    public func setTrackFlag(_ id: TrackID, _ body: @escaping (inout Track) -> Void) {
        store.updateWithoutUndo { p in
            guard let i = p.trackIndex(id: id) else { return }
            body(&p.tracks[i])
        }
    }

    public func toggleArm(_ id: TrackID) { setTrackFlag(id) { $0.isArmed.toggle() } }

    public func muteAll(_ mute: Bool) {
        store.updateWithoutUndo { p in for i in p.tracks.indices where p.tracks[i].kind == .audio { p.tracks[i].isMuted = mute } }
    }

    /// Solo honouring the exclusive/additive preference.
    public func toggleSolo(_ id: TrackID) {
        let exclusive = settings.prefs.playback.soloMode == .exclusive
        store.updateWithoutUndo { p in
            guard let i = p.trackIndex(id: id) else { return }
            let newValue = !p.tracks[i].isSoloed
            if exclusive && newValue { for j in p.tracks.indices { p.tracks[j].isSoloed = false } }
            p.tracks[i].isSoloed = newValue
        }
    }

    public func splitStereo(panned: Bool) {
        let ids = selectedAudioTracks.filter { $0.channelCount == 2 }.map(\.id)
        edit(panned ? "Split Stereo Track" : "Split Stereo to Mono") { p, _ in for id in ids { try Edit.splitStereo(&p, id: id, panned: panned) } }
    }

    public func makeStereoTrack() {
        let mono = selectedAudioTracks.filter { $0.channelCount == 1 }
        guard mono.count == 2 else {
            toast("Select two mono tracks to combine.", style: .warning)
            return
        }
        edit("Make Stereo Track") { p, _ in try Edit.makeStereo(&p, leftID: mono[0].id, rightID: mono[1].id) }
    }

    public func swapChannels() {
        let ids = selectedAudioTracks.filter { $0.channelCount == 2 }.map(\.id)
        edit("Swap Stereo Channels") { p, _ in for id in ids { Edit.swapChannels(&p, id: id) } }
    }

    public func align(_ mode: Edit.Alignment, moveSelection: Bool) {
        edit(mode.rawValue) { p, s in Edit.align(&p, &s, mode, moveSelection: moveSelection) }
    }

    public func sortTracks(_ key: Edit.TrackSort) { edit("Sort Tracks") { p, _ in Edit.sortTracks(&p, by: key) } }

    public func setSyncLockSelected(_ on: Bool) {
        let ids = selection.trackIDs
        edit(on ? "Keep Tracks in Sync" : "Stop Keeping Tracks in Sync") { p, _ in Edit.setSyncLockGroup(&p, ids: ids, grouped: on) }
    }

    // MARK: Selection

    public func select(_ body: (Project, inout Selection) -> Void) {
        var s = selection
        body(project, &s)
        selection = s
    }

    public func selectAll() { select { SelectionOps.selectAll($0, &$1) } }
    public func selectNone() { select { _, s in SelectionOps.selectNone(&s) } }

    public func selectTrackOnly(_ id: TrackID, extend: Bool) {
        var s = selection
        if extend {
            if s.trackIDs.contains(id) { s.trackIDs.remove(id) } else { s.trackIDs.insert(id) }
        } else {
            s.trackIDs = [id]
        }
        selection = s
    }

    public func storeSelection() { timeline.storedSelection = selection }
    public func retrieveSelection() { if let s = timeline.storedSelection { selection = s } }

    public func selectionToZeroCrossings() {
        let s = selection
        let a = SelectionOps.nearestZeroCrossing(project, store: store.blocks, trackIDs: s.trackIDs, near: s.start)
        let b = s.isCursor ? a : SelectionOps.nearestZeroCrossing(project, store: store.blocks, trackIDs: s.trackIDs, near: s.end)
        select { _, sel in sel.setRange(a, b) }
    }

    /// Moves the playhead to `t` and clears the time selection there (Paste Here, Add Audio Here, scripts'
    /// setCursor). With `extend`, selects from the selection's far edge to `t` instead.
    public func moveCursor(to t: Double, extend: Bool = false) {
        select { _, s in
            if extend {
                let anchor = abs(t - s.start) < abs(t - s.end) ? s.end : s.start
                s.setRange(anchor, t)
            } else {
                s.setCursor(t)
            }
        }
        setPlayhead(extend ? min(selection.start, t) : t)
    }

    public func jumpToNextClipBoundary(forward: Bool) {
        let t = selection.isCursor ? playheadPosition : (forward ? selection.end : selection.start)
        let target = forward ? SelectionOps.nextClipBoundary(project, selection, after: t) : SelectionOps.previousClipBoundary(project, selection, before: t)
        if let target { moveCursor(to: target) }
    }

    /// Previous / Next Marker (⌥← / ⌥→): the playhead goes to the marker and the marker is selected; the time
    /// selection is not changed (§1.5).
    public func selectNextLabel(forward: Bool) {
        let t = playheadTime
        guard let l = forward ? SelectionOps.nextLabel(project, after: t) : SelectionOps.previousLabel(project, before: t) else {
            toast(forward ? "No marker after the playhead" : "No marker before the playhead", style: .warning)
            return
        }
        select { _, s in s.labelIDs = [l.id]; s.clipIDs = [] }
        setPlayhead(l.start)
    }
}
