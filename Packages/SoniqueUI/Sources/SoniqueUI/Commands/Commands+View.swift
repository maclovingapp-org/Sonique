import AppKit
import SoniqueCore

extension CommandRegistry {
    func registerViewCommands() {
        let c = "View"
        doc("view.zoomIn", "Zoom In", c, image: "plus.magnifyingglass") { $0.timeline.zoom(by: 2, anchorX: $0.zoomAnchorX) }
        doc("view.zoomOut", "Zoom Out", c, image: "minus.magnifyingglass") { $0.timeline.zoom(by: 0.5, anchorX: $0.zoomAnchorX) }
        doc("view.zoomNormal", "Zoom Normal", c) { $0.timeline.zoom(by: 100 / $0.timeline.pointsPerSecond, anchorX: $0.zoomAnchorX) }
        doc("view.zoomSelection", "Zoom to Selection", c, enabled: { $0.hasSelection }, reason: { _ in "Choose Range and drag across the audio first" }) { $0.timeline.zoom(to: $0.selection.range) }
        doc("view.zoomToggle", "Zoom Toggle", c) { d in
            let t = d.timeline
            let target = abs(t.pointsPerSecond - t.zoomPresetA) < 1e-6 ? t.zoomPresetB : t.zoomPresetA
            t.zoom(by: target / t.pointsPerSecond, anchorX: d.zoomAnchorX)
        }
        doc("view.fitWidth", "Fit Project", c, image: "arrow.left.and.right") { $0.fitToWidth() }
        doc("view.fitHeight", "Fit Tracks", c, image: "arrow.up.and.down") { $0.fitToHeight() }
        doc("view.collapseAll", "Collapse All Tracks", c) { d in d.store.updateWithoutUndo(marksDocument: false) { p in for i in p.tracks.indices { p.tracks[i].isCollapsed = true } } }
        doc("view.expandAll", "Expand All Tracks", c) { d in d.store.updateWithoutUndo(marksDocument: false) { p in for i in p.tracks.indices { p.tracks[i].isCollapsed = false } } }
        doc("view.showEnvelopes", "Show Volume Curves", c, checked: { $0.timeline.showEnvelopes }) { $0.timeline.showEnvelopes.toggle() }
        doc("view.skipToSelectionStart", "Scroll to Selection Start", c) { d in d.timeline.reveal(d.selection.start, page: false) }
        doc("view.skipToSelectionEnd", "Scroll to Selection End", c) { d in d.timeline.reveal(d.selection.end, page: false) }
        doc("view.scrollLeftPage", "Scroll Left", c) { $0.timeline.scroll(byPoints: -$0.timeline.visibleWidth * 0.8) }
        doc("view.scrollRightPage", "Scroll Right", c) { $0.timeline.scroll(byPoints: $0.timeline.visibleWidth * 0.8) }
        for mode in TrackViewMode.allCases {
            doc(CommandID("view.trackView.\(mode.rawValue)"), mode == .multiview ? "Waveform and Spectrogram" : mode.rawValue.capitalized, "View ▸ Track Display",
                enabled: { !$0.selectedAudioTracks.isEmpty },
                checked: { d in d.selectedAudioTracks.first?.view.mode == mode }, reason: { _ in "Select a track first" }) { d in
                let ids = d.selection.trackIDs
                d.store.updateWithoutUndo { p in for i in p.tracks.indices where ids.contains(p.tracks[i].id) { p.tracks[i].view.mode = mode } }
            }
        }
        for p in PanelKind.allCases {
            doc(CommandID("view.panel.\(p.rawValue)"), p.title, p.isAdvanced ? "View ▸ Panels ▸ Advanced" : "View ▸ Panels", image: p.systemImage, checked: { $0.panels.isInFront(p) }) { d in
                d.panels.toggle(p)
            }
        }
        for f in TimeFormat.allCases {
            doc(CommandID("view.timeFormat.\(f.id)"), f.rawValue, "View ▸ Time Format", checked: { $0.timeline.timeFormat == f }) { $0.timeline.timeFormat = f }
        }
        for s in SnapMode.allCases {
            doc(CommandID("view.snap.\(s.id)"), s.menuTitle, "View ▸ Snap", checked: { $0.timeline.snap == s }) { $0.timeline.snap = s }
        }
        // Saved layouts: under View ▸ Panels ▸ Advanced ▸ Layouts, front window only, no shortcuts (C-28).
        for (n, w) in Workspace.numbered {
            app(CommandID("view.workspace.\(n)"), w.name, "View ▸ Panels ▸ Advanced ▸ Layouts") { ctx in
                WorkspaceManager.shared.apply(w, to: ctx.document)
            }
        }
        app("view.saveWorkspace", "Save Layout…", "View ▸ Panels ▸ Advanced ▸ Layouts") { ctx in WorkspaceManager.shared.promptSave(from: ctx.document) }
        doc("view.snapEdges", "Clip and Marker Edges", "View ▸ Snap", checked: { $0.settings.prefs.behaviors.snapToClipsAndLabels }) { d in
            d.settings.prefs.behaviors.snapToClipsAndLabels.toggle()
        }
        app("view.pinnedPlayhead", "Keep Playhead Centered", c, checked: { $0.app.settings.prefs.playback.pinnedPlayhead }) { $0.app.settings.prefs.playback.pinnedPlayhead.toggle() }
    }
}
