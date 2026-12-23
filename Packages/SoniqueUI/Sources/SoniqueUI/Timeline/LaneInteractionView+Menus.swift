import AppKit
import SoniqueCore

/// NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem, NSMenuItemValidation {
    private let handler: () -> Void
    /// Menus auto-enable any item whose target handles its action, so `isEnabled` alone is ignored;
    /// validation keeps a disabled item disabled.
    private let allowed: Bool

    init(_ title: String, image: String? = nil, state: Bool = false, enabled: Bool = true, _ handler: @escaping () -> Void) {
        self.handler = handler
        self.allowed = enabled
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        isEnabled = enabled
        self.state = state ? .on : .off
        if let image { self.image = NSImage(systemSymbolName: image, accessibilityDescription: nil) }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() { if allowed { handler() } }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { allowed }
}

extension LaneInteractionView {
    /// One builder for every lane menu (T-03, T-37, T-38, T-40). Inside the time selection: the selection
    /// menu. On a clip: the clip menu, acting on the clip selection. On a marker: the marker menu. Elsewhere:
    /// the lane menu. Items for registered commands take their names, shortcuts and rules from the registry.
    override func rightMouseDown(with event: NSEvent) {
        let p = point(event)
        guard let menu = contextMenu(at: p) else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    func contextMenu(at p: CGPoint) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let t = geometry.t(p.x)
        let hit = geometry.hit(at: p, envelopeMode: envelopeMode)
        let lane = layout.lane(atY: p.y)
        let sel = model.selection
        // Inside the time selection on a selected track: keep the selection and offer what acts on it.
        if !sel.isCursor, let lane, sel.trackIDs.contains(lane.trackID), t >= sel.start, t <= sel.end {
            selectionMenu(menu)
            return menu
        }
        switch hit {
        case let .clipHeader(tid, cid), let .clipBody(tid, cid, _, _), let .trimEdge(tid, cid, _), let .stretchEdge(tid, cid, _), let .fadeHandle(tid, cid, _), let .envelopePoint(tid, cid, _):
            if !model.selection.clipIDs.contains(cid) { selectClip(cid, track: tid, extend: false) }
            clipMenu(menu, clipID: cid, trackID: tid, at: t)
        case let .label(tid, lid, _):
            model.select { _, s in s.labelIDs = [lid]; s.clipIDs = [] }
            markerMenu(menu, labelID: lid, trackID: tid)
        case let .empty(tid), let .timePoint(tid, _), let .laneResize(tid):
            laneMenu(menu, trackID: tid, at: snap(t))
        case .selectionEdge:
            selectionMenu(menu)
        case .none:
            menu.addItem(.command("tracks.addMono", document: model, title: "Add Audio Track"))
            menu.addItem(.command("tracks.addLabel", document: model, title: "Add Marker Track"))
            menu.addItem(.command("file.importAudio", document: model))
        }
        return menu
    }

    func selectionMenu(_ menu: NSMenu) {
        for id in ["edit.cut", "edit.copy", "edit.paste", "-", "edit.delete", "edit.silence", "edit.trim", "edit.split", "-",
                   "fx.sonique.fadeIn", "fx.sonique.fadeOut"] as [CommandID] {
            if id == "-" { menu.addItem(.separator()) } else { menu.addItem(.command(id, document: model)) }
        }
        let m = model
        menu.addItem(ClosureMenuItem("Effects…", image: "wand.and.stars", enabled: !m.blocksEditing) { m.showEffectPicker = true })
        menu.addItem(.separator())
        menu.addItem(.command("transport.playSelection", document: model))
        menu.addItem(.command("file.exportSelection", document: model))
    }

    func laneMenu(_ menu: NSMenu, trackID tid: TrackID, at t: Double) {
        let m = model
        let track = model.project.track(id: tid)
        let blocked = model.blocksEditing
        if track?.kind == .label {
            menu.addItem(ClosureMenuItem("Add Marker Here", image: "flag", enabled: !blocked && track?.isLocked == false) { [weak self] in
                m.edit(CommandRegistry.title("edit.addLabelAtPlayback")) { proj, s in s.trackIDs = [tid]; m.editingLabelID = Edit.addLabel(&proj, &s, start: t) }
                if let id = m.editingLabelID { self?.beginLabelEdit(id) }
            })
        }
        menu.addItem(ClosureMenuItem("Paste Here", image: "doc.on.clipboard", enabled: !blocked && model.canPaste) {
            m.moveCursor(to: t); m.select { _, s in s.trackIDs = [tid] }
            m.paste()
        })
        if track?.kind == .audio {
            menu.addItem(ClosureMenuItem("Add Audio Here…", image: "plus", enabled: !blocked) {
                m.moveCursor(to: t); m.select { _, s in s.trackIDs = [tid] }
                m.showImportPanel(kind: .audio)
            })
            menu.addItem(ClosureMenuItem("Record Here", image: "record.circle", enabled: !blocked && m.recordDisabledReason == nil) {
                m.moveCursor(to: t)
                m.setRecordTarget(tid)
                m.record()
            })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(CommandRegistry.title("select.trackStartToEnd"), enabled: !blocked) {
            m.select { p, s in
                guard let tr = p.track(id: tid) else { return }
                s.setRange(tr.startTime, max(tr.endTime, tr.startTime))
                s.trackIDs = [tid]
                s.clipIDs = []
                s.labelIDs = []
            }
        })
    }

    func markerMenu(_ menu: NSMenu, labelID lid: LabelID, trackID tid: TrackID) {
        let m = model
        guard let (ti, li) = model.project.locate(label: lid) else { return }
        let l = model.project.tracks[ti].labels[li]
        let editable = !model.project.tracks[ti].isLocked && !model.blocksEditing
        menu.addItem(ClosureMenuItem("Rename Marker", image: "pencil", enabled: editable) { [weak self] in self?.beginLabelEdit(lid) })
        menu.addItem(ClosureMenuItem("Delete Marker", image: "trash", enabled: editable) {
            m.edit(CommandRegistry.title("edit.delete")) { p, s in Edit.deleteLabels(&p, ids: [lid]); s.labelIDs = [] }
        })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Play from Marker", image: "play") { m.moveCursor(to: l.start); m.play() })
        if !l.isPoint {
            menu.addItem(ClosureMenuItem("Select Audio Under Marker") {
                m.select { p, s in
                    s.setRange(l.start, l.end)
                    s.trackIDs = Set(p.audioTracks.map(\.id))
                    s.labelIDs = []
                    s.clipIDs = []
                }
            })
        }
    }

    func clipMenu(_ menu: NSMenu, clipID cid: ClipID, trackID tid: TrackID, at t: Double) {
        guard let (ti, ci) = model.project.locate(clip: cid) else { return }
        let clip = model.project.tracks[ti].clips[ci]
        let m = model
        // Locked clips and clips on locked tracks are never changed (T-04).
        let editable = !clip.isLocked && !model.project.tracks[ti].isLocked && !model.blocksEditing
        let count = Edit.expandGroups(model.project, ids: model.selection.clipIDs).count
        let noun = count > 1 ? "\(count) Clips" : "Clip"
        // Clipboard and removal act on the whole clip selection (T-38).
        func guarded(_ item: NSMenuItem, needsEdit: Bool = true) -> NSMenuItem {
            if needsEdit && !editable { item.isEnabled = false; item.toolTip = "Locked. Unlock it first." }
            return item
        }
        menu.addItem(guarded(.command("edit.cut", document: model, title: count > 1 ? "Cut \(noun)" : nil)))
        menu.addItem(guarded(.command("edit.copy", document: model, title: count > 1 ? "Copy \(noun)" : nil), needsEdit: false))
        menu.addItem(.command("edit.paste", document: model))
        menu.addItem(guarded(.command("edit.delete", document: model, title: "Delete \(noun)")))
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Split Here", image: "scissors", enabled: editable) {
            m.edit("Split") { p, s in
                if let i = p.trackIndex(id: tid) { Edit.splitTrack(&p.tracks[i], at: t) }
                s.clipIDs = []
            }
        })
        menu.addItem(guarded(.command("edit.duplicate", document: model, title: "Duplicate \(noun)")))
        menu.addItem(ClosureMenuItem("Rename…", image: "pencil", enabled: editable) { [weak self] in self?.beginClipRename(cid) })
        let colors = NSMenuItem(title: "Color", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for c in ClipColor.allCases {
            sub.addItem(ClosureMenuItem(c == .track ? "Track Color" : c.rawValue.capitalized, state: clip.color == c, enabled: editable) { m.updateClip(cid, name: "Change Clip Color") { $0.color = c } })
        }
        colors.submenu = sub
        menu.addItem(colors)
        menu.addItem(ClosureMenuItem(clip.envelope.points.isEmpty ? "Edit Volume Curve" : "Reset Volume Curve", image: "chart.line.uptrend.xyaxis", enabled: editable) {
            if clip.envelope.points.isEmpty { m.timeline.showEnvelopes = true } else { m.updateClip(cid, name: "Reset Volume Curve") { $0.envelope.points = [] } }
        })
        let lockTitle = clip.isLocked ? "Unlock" : CommandRegistry.title("edit.clipLock")
        menu.addItem(ClosureMenuItem(lockTitle, state: clip.isLocked, enabled: !model.project.tracks[ti].isLocked && !model.blocksEditing) {
            m.updateClip(cid, name: lockTitle) { $0.isLocked.toggle() }
        })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Export Clip…", image: "square.and.arrow.up", enabled: !model.blocksEditing) {
            m.select { _, s in s.setRange(clip.start, clip.end); s.trackIDs = [tid]; s.clipIDs = [] }
            m.sheet = .export(.selection)
        })
        menu.addItem(ClosureMenuItem("Show in Inspector", image: "info.circle") { m.panels.show(.inspector) })
        // Expert items under Advanced (T-40).
        let advanced = NSMenuItem(title: "Advanced", action: nil, keyEquivalent: "")
        let adv = NSMenu()
        adv.autoenablesItems = false
        adv.addItem(ClosureMenuItem("Reset Speed and Pitch", enabled: editable && clip.needsRender(projectRate: model.project.sampleRate)) {
            m.run("edit.clipResetStretch")
        })
        adv.addItem(ClosureMenuItem("Render Clip", enabled: editable && clip.hasValidCache(projectRate: model.project.sampleRate)) {
            m.edit("Render Clip") { p, _ in
                guard let (ti, ci) = p.locate(clip: cid), !p.tracks[ti].isLocked, !p.tracks[ti].clips[ci].isLocked,
                      let flat = try? p.tracks[ti].clips[ci].flattened(projectRate: p.sampleRate) else { return }
                p.tracks[ti].clips[ci] = flat
            }
        })
        if !clip.spectralMask.isEmpty {
            adv.addItem(ClosureMenuItem("Clear Spectral Brush Strokes", enabled: editable) { m.updateClip(cid, name: "Clear Spectral Brush") { $0.spectralMask = []; $0.renderCache = nil } })
        }
        adv.addItem(ClosureMenuItem("Crossfade Overlaps", state: clip.crossfadeOverlaps, enabled: editable) { m.updateClip(cid, name: "Crossfade Overlaps") { $0.crossfadeOverlaps.toggle() } })
        adv.addItem(.command("edit.clipBringToFront", document: model))
        adv.addItem(.command("edit.groupClips", document: model))
        adv.addItem(.command("edit.ungroupClips", document: model))
        advanced.submenu = adv
        menu.addItem(advanced)
    }
}

extension DocumentModel {
    /// Runs a registered command against this document.
    @discardableResult
    public func run(_ id: CommandID) -> Bool { AppController.shared.run(id, document: self) }
}
