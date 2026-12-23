import AppKit
import SoniqueCore

extension CommandRegistry {
    func registerEditCommands() {
        let c = "Edit"
        doc("edit.undo", "Undo", c, image: "arrow.uturn.backward", enabled: { $0.store.canUndo }) { $0.store.undo() }
        doc("edit.redo", "Redo", c, image: "arrow.uturn.forward", enabled: { $0.store.canRedo }) { $0.store.redo() }
        doc("edit.cut", "Cut", c, image: "scissors", enabled: { $0.editTarget != .nothing }) { $0.cut() }
        doc("edit.delete", "Delete", c, image: "delete.left", enabled: { $0.editTarget != .nothing }, reason: { _ in "Select audio, a clip or a marker first" }) { $0.deleteSelection() }
        doc("edit.copy", "Copy", c, image: "doc.on.doc", enabled: { $0.editTarget != .nothing }) { $0.copy() }
        doc("edit.paste", "Paste", c, image: "doc.on.clipboard", enabled: { $0.canPaste }) { $0.paste() }
        doc("edit.pasteNew", "Paste as New Track", c, enabled: { _ in ClipboardService.shared.content != nil }) { $0.pasteNew() }
        doc("edit.duplicate", "Duplicate", c, image: "plus.square.on.square", enabled: { $0.editTarget != .nothing }) { $0.duplicateSelection() }
        doc("edit.splitCut", "Cut and Leave Gap", c, enabled: { $0.selectedAudioRangeHasContent }, reason: { _ in "Choose Range and drag across the audio first" }) { $0.splitCut() }
        doc("edit.splitDelete", "Delete and Leave Gap", c, enabled: { $0.selectedAudioRangeHasContent }, reason: { _ in "Choose Range and drag across the audio first" }) { $0.splitDelete() }
        doc("edit.silence", "Silence Selection", c, image: "speaker.slash", enabled: { $0.selectedAudioRangeHasContent }, reason: { _ in "Choose Range and drag across the audio first" }) { $0.silenceSelection() }
        doc("edit.trim", "Trim to Selection", c, image: "crop", enabled: { $0.selectedAudioRangeHasContent }, reason: { _ in "Choose Range and select the part to keep" }) { $0.trimToSelection() }
        doc("edit.rippleDelete", "Delete on All Tracks", c, enabled: { $0.hasSelection }, reason: { _ in "Choose Range and drag across the audio first" }) { $0.rippleDeleteAllTracks() }
        doc("edit.insertPreserveSync", "Paste and Keep Tracks in Sync", c, enabled: { _ in ClipboardService.shared.content != nil }) { $0.insertPreservingSync() }
        doc("edit.split", "Split", c, image: "scissors", enabled: { $0.canSplitAudio }, reason: { _ in "Put the playhead inside a clip, or select audio" }) { $0.split() }
        doc("edit.splitNew", "Split to New Track", c, enabled: { $0.selectedAudioRangeHasContent }, reason: { _ in "Choose Range and drag across the audio first" }) { $0.splitNew() }
        doc("edit.join", "Join Clips", c, image: "rectangle.compress.vertical", enabled: { $0.selectedAudioRangeHasContent }, reason: { _ in "Select across the clips to join" }) { $0.join() }
        doc("edit.detachAtSilences", "Remove Silences…", c, enabled: { $0.hasAudioTracks }) { $0.sheet = .splitAtSilences(detach: true) }
        doc("edit.splitAtSilences", "Split at Silences…", c, enabled: { $0.hasAudioTracks }) { $0.sheet = .splitAtSilences(detach: false) }
        doc("edit.editLabels", "Edit Markers…", c, image: "tablecells") { $0.sheet = .labelEditor }
        doc("edit.addLabel", "Add Marker at Selection", c, image: "flag") { $0.addLabelAtSelection() }
        doc("edit.addLabelAtPlayback", "Add Marker", c, image: "flag") { $0.addMarker() }
        doc("edit.pasteTextToLabel", "Paste Text as New Marker", c) { $0.pasteTextToNewLabel() }
        app("edit.typeToCreateLabel", "Type to Create a Marker", c, checked: { $0.app.settings.prefs.behaviors.typeToCreateLabel }) { ctx in
            ctx.app.settings.prefs.behaviors.typeToCreateLabel.toggle()
        }
        for op in Edit.LabeledAudioOperation.allCases {
            doc(CommandID("edit.labeled.\(op)"), op.markedTitle, "Edit ▸ Markers ▸ Marked Audio") { $0.labeledAudio(op) }
        }
        doc("edit.nudgeLeft", "Nudge Clip Left", c, enabled: { !$0.selection.clipIDs.isEmpty }) { d in d.moveSelectedClips(by: -d.settings.prefs.behaviors.nudgeAmount) }
        doc("edit.nudgeRight", "Nudge Clip Right", c, enabled: { !$0.selection.clipIDs.isEmpty }) { d in d.moveSelectedClips(by: d.settings.prefs.behaviors.nudgeAmount) }
        doc("edit.groupClips", "Group Clips", c, enabled: { $0.selection.clipIDs.count > 1 }) { $0.groupSelectedClips() }
        doc("edit.ungroupClips", "Ungroup Clips", c, enabled: { !$0.selection.clipIDs.isEmpty }) { $0.ungroupSelectedClips() }
        doc("edit.deleteClips", "Delete Clips", c, enabled: { !$0.selection.clipIDs.isEmpty }) { $0.deleteSelectedClips() }
        doc("edit.clipLock", "Lock Clip", c, enabled: { !$0.selection.clipIDs.isEmpty }, checked: { d in
            d.selection.clipIDs.contains { id in d.project.locate(clip: id).map { d.project.tracks[$0.track].clips[$0.clip].isLocked } ?? false }
        }) { d in
            let ids = d.selection.clipIDs
            let lock = !(ids.contains { id in d.project.locate(clip: id).map { d.project.tracks[$0.track].clips[$0.clip].isLocked } ?? false })
            d.edit(lock ? "Lock Clip" : "Unlock Clip") { p, _ in for id in ids { Edit.updateClip(&p, id: id) { $0.isLocked = lock } } }
        }
        doc("edit.clipBringToFront", "Bring Clip to Front", c, enabled: { !$0.selection.clipIDs.isEmpty }) { d in
            let ids = d.selection.clipIDs
            d.edit("Bring to Front") { p, _ in Edit.bringToFront(&p, ids: ids) }
        }
        doc("edit.clipResetStretch", "Reset Clip Speed and Pitch", c, enabled: { !$0.selection.clipIDs.isEmpty }) { d in
            let ids = d.selection.clipIDs
            d.edit("Reset Clip Speed and Pitch") { p, _ in
                for id in ids { Edit.updateClip(&p, id: id) { c in
                    let end = c.start
                    Edit.stretchClip(&c, toDuration: Double(c.visibleSourceLength) / c.sampleRate / c.speed, anchorLeft: true)
                    c.start = end
                    Edit.setClipSpeed(&c, 1)
                    Edit.setClipPitch(&c, cents: 0)
                } }
            }
        }
    }
}

extension Edit.LabeledAudioOperation {
    /// The menu title: what happens to the audio under range markers.
    var markedTitle: String {
        switch self {
        case .cut: "Cut Marked Audio"
        case .delete: "Delete Marked Audio"
        case .splitCut: "Cut Marked Audio and Leave Gap"
        case .splitDelete: "Delete Marked Audio and Leave Gap"
        case .silence: "Silence Marked Audio"
        case .copy: "Copy Marked Audio"
        case .split: "Split at Markers"
        case .join: "Join Marked Clips"
        case .disjoin: "Detach at Markers"
        }
    }
}
