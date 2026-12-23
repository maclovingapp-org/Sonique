import AppKit
import SoniqueCore
import SoniqueRender

extension LaneInteractionView {
    func laneIndex(_ p: CGPoint) -> Int {
        if let l = layout.lane(atY: p.y) { return l.index }
        return max(layout.lanes.count - 1, 0)
    }

    func trackIDs(fromLane a: Int, to b: Int) -> Set<TrackID> {
        let lo = max(min(a, b), 0), hi = min(max(a, b), model.project.tracks.count - 1)
        guard lo <= hi else { return [] }
        return Set(model.project.tracks[lo...hi].map(\.id))
    }

    // MARK: Selection tool (UX rebuild §1.5)

    /// Mouse-down with the Select tool. Double-clicks and ⌥-clicks act at once; everything else waits for
    /// either a click (mouse-up within 4 pt) or a drag (past 4 pt), so a shaky click never moves, trims or
    /// micro-selects anything (T-06).
    func mouseDownSelectionTool(_ p: CGPoint, hit: LaneHit, event: NSEvent) {
        let t = geometry.t(p.x)
        let clicks = event.clickCount
        let flags = event.modifierFlags
        switch hit {
        case let .clipHeader(_, cid) where clicks == 2:
            beginClipRename(cid)
            return
        case let .clipBody(tid, cid, spectral, _):
            if envelopeMode && !spectral, nearEnvelope(tid, cid, at: p), let idx = addEnvelopePoint(tid, cid, at: p) {
                drag = .envelope(cid, index: idx, curveMode: false, startY: p.y, startCurve: 0)
                return
            }
            if clicks == 2 {
                // Double-click: the whole clip as a time selection.
                timeline.moveClipsByDefault = false
                model.select { SelectionOps.selectClip($0, &$1, trackID: tid, at: t); $1.clipIDs = []; $1.labelIDs = [] }
                if !model.isPlaying { model.setPlayhead(model.selection.start, reveal: false) }
                return
            }
        case let .envelopePoint(_, cid, idx):
            if clicks == 2 {
                model.updateClip(cid, name: "Delete Volume Point") { c in if c.envelope.points.indices.contains(idx) { c.envelope.points.remove(at: idx) } }
                return
            }
            let curve = model.project.locate(clip: cid).map { model.project.tracks[$0.track].clips[$0.clip].envelope.points[idx].curve } ?? 0
            drag = .envelope(cid, index: idx, curveMode: flags.contains(.command), startY: p.y, startCurve: curve)
            return
        case let .label(_, lid, part) where clicks == 2 && part == .text:
            beginLabelEdit(lid)
            return
        case let .timePoint(tid, idx) where clicks == 2:
            model.updateTrack(tid, name: "Delete Speed Point") { tr in if tr.timeEnvelope.points.indices.contains(idx) { tr.timeEnvelope.points.remove(at: idx) } }
            return
        case .laneResize where clicks == 2:
            // Double-click the resize edge: back to automatic heights.
            model.restoreAutoTrackHeights()
            return
        case let .empty(tid):
            guard let track = model.project.track(id: tid) else { return }
            if track.kind == .time, let lane = layout.lane(for: tid) {
                let v = geometry.timeTrackValue(atY: p.y, track: track, lane: lane)
                model.updateTrack(tid, name: "Add Speed Point") { $0.timeEnvelope.insert(EnvelopePoint(time: t, value: v)) }
                if let idx = model.project.track(id: tid)?.timeEnvelope.points.firstIndex(where: { abs($0.time - t) < 1e-9 }) {
                    baseProject = model.project
                    drag = .timePoint(tid, index: idx)
                }
                return
            }
            if track.kind == .label && clicks == 2 && !track.isLocked {
                model.edit(CommandRegistry.title("edit.addLabelAtPlayback")) { p, s in
                    s.trackIDs = [tid]
                    model.editingLabelID = Edit.addLabel(&p, &s, start: snap(t))
                }
                return
            }
        default:
            break
        }
        // A press on a clip's title selects the clip at once (and a drag then moves it).
        if case let .clipHeader(tid, cid) = hit { selectClip(cid, track: tid, extend: flags.contains(.shift) || flags.contains(.command)) }
        drag = .pending(origin: p, hit: hit, flags: flags)
    }

    /// Turns a pending press into a drag once the pointer has moved 4 pt.
    func beginDrag(from origin: CGPoint, hit: LaneHit, flags: NSEvent.ModifierFlags) {
        let t = geometry.t(origin.x)
        let shift = flags.contains(.shift)
        switch hit {
        case let .clipHeader(tid, cid):
            beginMove(cid, track: tid, origin: origin, extend: false)
        case let .clipBody(tid, cid, spectral, _):
            if timeline.moveClipsByDefault != flags.contains(.command) {
                // Command temporarily switches between whole clips and ranges.
                if !model.selection.clipIDs.contains(cid) { selectClip(cid, track: tid, extend: false) }
                beginMove(cid, track: tid, origin: origin, extend: false)
            } else {
                beginTimeSelection(at: origin, trackID: tid, shift: shift, spectral: spectral && spectralEnabled(tid))
            }
        case let .trimEdge(tid, cid, left), let .stretchEdge(tid, cid, left):
            guard isEditable(cid) else { refuseLocked(tid); return }
            // ⌥-drag changes the clip's speed (stretch); a plain drag trims (T-07).
            drag = flags.contains(.option) ? .stretching(cid, left: left) : .trimming(cid, left: left)
        case let .fadeHandle(tid, cid, fadeIn):
            guard isEditable(cid) else { refuseLocked(tid); return }
            drag = .fading(cid, fadeIn: fadeIn)
        case let .selectionEdge(left):
            model.activeSelectionEdgeIsStart = left
            drag = .adjustingSelection(left: left)
        case let .label(tid, lid, part):
            guard let (ti, li) = model.project.locate(label: lid) else { return }
            guard !model.project.tracks[ti].isLocked else { refuseLocked(tid); return }
            let l = model.project.tracks[ti].labels[li]
            model.select { _, s in s.labelIDs = [lid]; s.clipIDs = [] }
            drag = .label(lid, part: part, grabTime: t, start: l.start, end: l.end, moved: false)
        case let .timePoint(tid, idx):
            drag = .timePoint(tid, index: idx)
        case let .laneResize(tid):
            drag = .resizingLane(tid, startY: origin.y, startHeight: model.project.track(id: tid)?.height ?? 128)
        case let .empty(tid):
            beginTimeSelection(at: origin, trackID: tid, shift: shift, spectral: false)
        case .envelopePoint, .none:
            drag = .none
        }
    }

    /// A click (no drag) with the Select tool (§1.5).
    func click(at p: CGPoint, hit: LaneHit, flags: NSEvent.ModifierFlags) {
        let t = snap(geometry.t(p.x))
        switch hit {
        case .clipHeader:
            break // selected on mouse-down
        case let .clipBody(tid, cid, _, _) where timeline.moveClipsByDefault && !flags.contains(.command):
            selectClip(cid, track: tid, extend: flags.contains(.shift))
        case let .label(_, lid, _):
            // Selecting a marker selects the marker only, never the audio under it (T-02, P-33).
            model.select { _, s in
                if flags.contains(.shift) || flags.contains(.command) {
                    if s.labelIDs.contains(lid) { s.labelIDs.remove(lid) } else { s.labelIDs.insert(lid) }
                } else {
                    s.labelIDs = [lid]
                }
                s.clipIDs = []
            }
        case let .clipBody(tid, _, _, _), let .empty(tid), let .trimEdge(tid, _, _), let .stretchEdge(tid, _, _), let .fadeHandle(tid, _, _), let .laneResize(tid), let .timePoint(tid, _):
            if flags.contains(.shift) {
                extendTimeSelection(to: t, trackID: tid)
            } else {
                clickPlayhead(at: t, trackID: tid)
            }
        case .selectionEdge:
            if let lane = layout.lane(atY: p.y) { clickPlayhead(at: t, trackID: lane.trackID) }
        case .envelopePoint:
            break
        case .none:
            // Under the last track: deselect.
            model.clearAudioSelection()
            model.select { _, s in s.trackIDs = [] }
        }
    }

    /// Click in a lane: the playhead goes there (playback jumps there and continues), the time selection is
    /// cleared and the track becomes the selected track.
    func clickPlayhead(at t: Double, trackID tid: TrackID) {
        model.select { _, s in
            s.setCursor(t)
            s.trackIDs = [tid]
            s.clipIDs = []
            s.labelIDs = []
            s.clearSpectral()
        }
        model.setPlayhead(t, reveal: false)
    }

    /// ⇧-click: extend the time selection from its far edge (or from the playhead).
    func extendTimeSelection(to t: Double, trackID tid: TrackID) {
        model.select { _, s in
            if s.isCursor {
                s.setRange(model.playheadPosition, t)
            } else {
                let anchor = abs(t - s.start) < abs(t - s.end) ? s.end : s.start
                s.setRange(anchor, t)
            }
            s.trackIDs.insert(tid)
            s.clipIDs = []
            s.labelIDs = []
        }
        model.activeSelectionEdgeIsStart = abs(model.selection.start - t) < 1e-9
    }

    func isEditable(_ cid: ClipID) -> Bool {
        guard let (ti, ci) = model.project.locate(clip: cid) else { return false }
        return !model.project.tracks[ti].isLocked && !model.project.tracks[ti].clips[ci].isLocked
    }

    /// A blocked edit keeps the selection, records no undo step and says why (T-10).
    func refuseLocked(_ tid: TrackID) {
        drag = .none
        let name = model.project.track(id: tid)?.name ?? "This track"
        if model.project.track(id: tid)?.isLocked == true {
            model.toast("\(name) is locked. Unlock it from its … menu.", style: .warning)
        } else {
            model.toast("That clip is locked. Unlock it from its menu.", style: .warning)
        }
    }

    func beginMove(_ cid: ClipID, track tid: TrackID, origin: CGPoint, extend: Bool) {
        let ids = Edit.editableClipIDs(model.project, model.selection.clipIDs.isEmpty ? [cid] : model.selection.clipIDs)
        guard !ids.isEmpty else { refuseLocked(tid); return }
        var o = [ClipID: Double]()
        for id in ids { if let (ti, ci) = model.project.locate(clip: id) { o[id] = model.project.tracks[ti].clips[ci].start } }
        drag = .movingClips(ids: ids, grabTime: geometry.t(origin.x), grabLane: laneIndex(origin), origin: o, moved: false)
        NSCursor.closedHand.set()
    }

    /// Envelope mode: only a click near the volume line adds a point; elsewhere the waveform still selects (T-13).
    func nearEnvelope(_ tid: TrackID, _ cid: ClipID, at p: CGPoint) -> Bool {
        guard let (ti, ci) = model.project.locate(clip: cid), let lane = layout.lane(for: tid) else { return false }
        let track = model.project.tracks[ti], clip = track.clips[ci]
        guard let wave = geometry.contentRects(track, body: geometry.clipRect(clip, lane: lane)).waveform else { return false }
        let v = clip.envelope.value(at: clip.localTime(at: geometry.t(p.x)))
        return abs(geometry.envelopeY(v, in: wave, zoom: track.view.verticalZoom) - p.y) < 10
    }

    func spectralEnabled(_ tid: TrackID) -> Bool { model.project.track(id: tid)?.view.spectrogram.spectralSelection ?? false }

    func hz(atY y: CGFloat, trackID: TrackID) -> Double? {
        guard let track = model.project.track(id: trackID), let lane = layout.lane(for: trackID) else { return nil }
        let body = CGRect(x: 0, y: lane.y + TimelineLayout.clipInset, width: 1, height: lane.height - 2 * TimelineLayout.clipInset)
        guard let spec = geometry.contentRects(track, body: body).spectrogram else { return nil }
        let scale = FrequencyScale(track.view.spectrogram, sampleRate: model.project.sampleRate)
        return scale.hz(forY: y - spec.minY, height: spec.height)
    }

    func beginTimeSelection(at p: CGPoint, trackID: TrackID, shift: Bool, spectral: Bool) {
        let t = snap(geometry.t(p.x))
        let lane = laneIndex(p)
        if shift {
            model.select { _, s in
                let anchor = abs(t - s.start) < abs(t - s.end) ? s.end : s.start
                s.setRange(anchor, t)
                s.trackIDs.insert(trackID)
            }
            drag = .adjustingSelection(left: t < model.selection.end && abs(t - model.selection.start) < 1e-9)
            return
        }
        let hz = spectral ? hz(atY: p.y, trackID: trackID) : nil
        model.select { _, s in
            s.setCursor(t)
            s.trackIDs = [trackID]
            s.clipIDs = []
            s.labelIDs = []
            s.clearSpectral()
        }
        drag = .selecting(anchorTime: t, anchorLane: lane, spectral: spectral, anchorHz: hz, trackID: trackID)
    }

    /// A clip selection also identifies its tracks and time span, so every action has the same target.
    func selectClip(_ cid: ClipID, track tid: TrackID, extend: Bool) {
        guard model.project.locate(clip: cid) != nil else { return }
        model.select { _, s in
            if extend {
                if s.clipIDs.contains(cid) { s.clipIDs.remove(cid) } else { s.clipIDs.insert(cid) }
            } else if !s.clipIDs.contains(cid) {
                s.clipIDs = [cid]
            }
            s.labelIDs = []
            let tracks = model.project.tracks.filter { t in t.clips.contains { s.clipIDs.contains($0.id) } }
            let clips = tracks.flatMap(\.clips).filter { s.clipIDs.contains($0.id) }
            s.trackIDs = Set(tracks.map(\.id))
            if let start = clips.map(\.start).min(), let end = clips.map(\.end).max() { s.setRange(start, end) }
        }
    }

    // MARK: Continue

    func continueDrag(to p: CGPoint, event: NSEvent) {
        let rawT = geometry.t(p.x)
        readout = nil
        switch drag {
        case .none:
            break
        case let .pending(origin, hit, flags):
            guard hypot(p.x - origin.x, p.y - origin.y) >= Self.dragThreshold else { return }
            beginDrag(from: origin, hit: hit, flags: flags)
            if case .pending = drag { drag = .none }
            continueDrag(to: p, event: event)
            return
        case let .selecting(anchor, anchorLane, spectral, anchorHz, tid):
            let t = snap(rawT)
            let lane = laneIndex(p)
            model.activeSelectionEdgeIsStart = t < anchor
            readout = ("\(DocumentModel.durationLabel(abs(t - anchor))) selected", p)
            model.select { _, s in
                s.setRange(anchor, t)
                s.trackIDs = spectral ? [tid] : trackIDs(fromLane: anchorLane, to: lane)
                if spectral, let a = anchorHz, let b = hz(atY: p.y, trackID: tid) {
                    s.lowHz = max(1, min(a, b))
                    s.highHz = max(a, b)
                }
            }
        case let .adjustingSelection(left):
            let t = snap(rawT)
            readout = ("\(DocumentModel.durationLabel(model.selection.duration)) selected", p)
            model.select { _, s in
                if left { s.setRange(t, s.end) } else { s.setRange(s.start, t) }
            }
            if model.selection.start == model.selection.end { break }
            // Crossing over flips the edge being dragged.
            if left && t > model.selection.end - 1e-12 { drag = .adjustingSelection(left: false) }
        case let .movingClips(ids, grab, grabLane, origin, _):
            guard let base = baseProject else { return }
            let first = origin.values.min() ?? 0
            let newFirst = snap(first + (rawT - grab), excluding: ids)
            let delta = max(newFirst, 0) - first
            let offset = event.modifierFlags.contains(.shift) ? 0 : laneIndex(p) - grabLane
            let audioOffset = audioLaneOffset(from: grabLane, by: offset)
            model.store.preview { proj, s in
                proj = base
                Edit.moveClips(&proj, ids: ids, by: delta, trackOffset: audioOffset)
                let selected = proj.tracks.filter { t in t.clips.contains { ids.contains($0.id) } }
                let clips = selected.flatMap(\.clips).filter { ids.contains($0.id) }
                s.trackIDs = Set(selected.map(\.id))
                if let start = clips.map(\.start).min(), let end = clips.map(\.end).max() { s.setRange(start, end) }
            }
            let destination = layout.lane(atY: p.y).flatMap { model.project.track(id: $0.trackID) }
            let message = destination?.isLocked == true ? "Track locked" : (destination?.name ?? "Move clip")
            readout = (message + String(format: " · %@%.2f s", delta >= 0 ? "+" : "−", abs(delta)), p)
            drag = .movingClips(ids: ids, grabTime: grab, grabLane: grabLane, origin: origin, moved: true)
        case let .trimming(cid, left):
            guard let base = baseProject else { return }
            let t = snap(rawT, excluding: [cid])
            if let c = model.project.locate(clip: cid).map({ model.project.tracks[$0.track].clips[$0.clip] }) {
                readout = ("Length \(DocumentModel.durationLabel(c.duration))", p)
            }
            model.store.preview { proj, _ in
                proj = base
                Edit.updateClip(&proj, id: cid) { c in if left { Edit.trimClipStart(&c, to: t) } else { Edit.trimClipEnd(&c, to: t) } }
            }
        case let .stretching(cid, left):
            guard let base = baseProject, let (ti, ci) = base.locate(clip: cid) else { return }
            let orig = base.tracks[ti].clips[ci]
            let t = snap(rawT, excluding: [cid])
            let newDuration = left ? orig.end - t : t - orig.start
            guard newDuration > 0.01 else { return }
            readout = (String(format: "Speed %.0f%%", 100 * orig.duration / newDuration), p)
            model.store.preview { proj, _ in
                proj = base
                Edit.updateClip(&proj, id: cid) { c in Edit.stretchClip(&c, toDuration: newDuration, anchorLeft: !left) }
            }
        case let .fading(cid, fadeIn):
            guard let base = baseProject else { return }
            model.store.preview { proj, _ in
                proj = base
                Edit.updateClip(&proj, id: cid) { c in
                    if fadeIn { c.fadeIn.length = max(0, rawT - c.start) } else { c.fadeOut.length = max(0, c.end - rawT) }
                    c.clampFades()
                }
            }
            if let c = model.project.locate(clip: cid).map({ model.project.tracks[$0.track].clips[$0.clip] }) {
                readout = ("Fade \(fadeIn ? "in" : "out") \(DocumentModel.durationLabel(fadeIn ? c.fadeIn.length : c.fadeOut.length))", p)
            }
        case let .envelope(cid, idx, curveMode, startY, startCurve):
            guard let base = baseProject, let (ti, ci) = base.locate(clip: cid), let lane = layout.lane(for: base.tracks[ti].id) else { return }
            let track = base.tracks[ti]
            let clip = base.tracks[ti].clips[ci]
            guard let wave = geometry.contentRects(track, body: geometry.clipRect(clip, lane: lane)).waveform else { return }
            model.store.preview { proj, _ in
                proj = base
                Edit.updateClip(&proj, id: cid) { c in
                    guard c.envelope.points.indices.contains(idx) else { return }
                    if curveMode {
                        c.envelope.points[idx].curve = min(max(startCurve + Double(startY - p.y) / 80, -1), 1)
                        return
                    }
                    let lo = idx > 0 ? c.envelope.points[idx - 1].time : c.localTime(at: c.start)
                    let hi = idx < c.envelope.points.count - 1 ? c.envelope.points[idx + 1].time : c.localTime(at: c.end)
                    c.envelope.points[idx].time = min(max(c.localTime(at: rawT), lo), hi)
                    c.envelope.points[idx].value = geometry.envelopeValue(atY: p.y, in: wave, zoom: track.view.verticalZoom)
                }
            }
        case let .label(lid, part, grab, start, end, _):
            guard let base = baseProject else { return }
            let d = rawT - grab
            model.store.preview { proj, sel in
                proj = base
                Edit.updateLabel(&proj, id: lid) { l in
                    switch part {
                    case .body, .text:
                        let ns = snap(start + d)
                        l.start = ns
                        l.end = ns + (end - start)
                    case .leftEdge: l.start = min(snap(start + d), l.end)
                    case .rightEdge: l.end = max(snap(end + d), l.start)
                    }
                }
                _ = sel
            }
            drag = .label(lid, part: part, grabTime: grab, start: start, end: end, moved: true)
        case let .timePoint(tid, idx):
            guard let base = baseProject, let track = base.track(id: tid), let lane = layout.lane(for: tid) else { return }
            let v = geometry.timeTrackValue(atY: p.y, track: track, lane: lane)
            model.store.preview { proj, _ in
                proj = base
                guard let i = proj.trackIndex(id: tid), proj.tracks[i].timeEnvelope.points.indices.contains(idx) else { return }
                proj.tracks[i].timeEnvelope.points[idx].time = max(0, snap(rawT))
                proj.tracks[i].timeEnvelope.points[idx].value = v
                proj.tracks[i].timeEnvelope.points.sort { $0.time < $1.time }
            }
        case let .resizingLane(tid, startY, startHeight):
            let h = max(40, min(800, startHeight + Double(p.y - startY)))
            model.freezeAutoTrackHeights()
            model.setTrackFlag(tid) { $0.height = h }
        case let .drawing(state):
            continueDrawing(state, at: p, event: event)
        case let .brushing(_, tid, startTime, startHz):
            let t0 = geometry.x(startTime)
            if let lane = layout.lane(for: tid) {
                _ = lane
                let y0 = yForHz(startHz, trackID: tid) ?? p.y
                rubberBand = CGRect(x: min(t0, p.x), y: min(y0, p.y), width: abs(p.x - t0), height: abs(p.y - y0))
            }
        case let .zoomRect(startX):
            rubberBand = CGRect(x: min(startX, p.x), y: 0, width: abs(p.x - startX), height: bounds.height)
        case let .trimTool(anchor, anchorLane, anchorX, moved):
            guard moved || abs(p.x - anchorX) >= Self.dragThreshold else { return }
            let t = snap(rawT)
            model.select { _, s in
                s.setRange(anchor, t)
                s.trackIDs = trackIDs(fromLane: anchorLane, to: laneIndex(p))
            }
            drag = .trimTool(anchorTime: anchor, anchorLane: anchorLane, anchorX: anchorX, moved: true)
        }
    }

    /// Converts a lane-index offset into an offset among audio tracks only.
    func audioLaneOffset(from lane: Int, by offset: Int) -> Int {
        guard offset != 0 else { return 0 }
        let tracks = model.project.tracks
        let target = min(max(lane + offset, 0), tracks.count - 1)
        let audio = tracks.indices.filter { tracks[$0].kind == .audio }
        guard let from = audio.firstIndex(where: { $0 >= min(lane, tracks.count - 1) }) else { return 0 }
        let to = audio.lastIndex(where: { $0 <= target }) ?? audio.firstIndex(where: { $0 >= target }) ?? from
        return offset > 0 ? max(0, to - from) : min(0, to - from)
    }

    func yForHz(_ hz: Double, trackID: TrackID) -> CGFloat? {
        guard let track = model.project.track(id: trackID), let lane = layout.lane(for: trackID) else { return nil }
        let body = CGRect(x: 0, y: lane.y + TimelineLayout.clipInset, width: 1, height: lane.height - 2 * TimelineLayout.clipInset)
        guard let spec = geometry.contentRects(track, body: body).spectrogram else { return nil }
        let scale = FrequencyScale(track.view.spectrogram, sampleRate: model.project.sampleRate)
        return spec.minY + scale.y(forHz: hz, height: spec.height)
    }

    // MARK: End

    func endDrag(at p: CGPoint, event: NSEvent) {
        readout = nil
        switch drag {
        case let .pending(_, hit, flags):
            click(at: p, hit: hit, flags: flags)
            return
        case .selecting:
            // The playhead moves to the start of the new time selection (§1.3).
            if !model.selection.isCursor && !model.isPlaying { model.setPlayhead(model.selection.start, reveal: false) }
            return
        case let .movingClips(ids, _, _, _, moved):
            if moved {
                model.store.commitPreview("Move Clip")
                // Overlapping audio plays together: say how to blend it (T-58).
                if ids.contains(where: { id in
                    guard let (ti, ci) = model.project.locate(clip: id) else { return false }
                    let c = model.project.tracks[ti].clips[ci]
                    return model.project.tracks[ti].clips.contains { $0.id != id && !ids.contains($0.id) && $0.range.overlaps(c.range) }
                }) {
                    model.hints.show("Overlapping audio plays together. Right-click ▸ Advanced ▸ Crossfade Overlaps blends it")
                }
            }
        case .trimming:
            model.store.commitPreview("Trim Clip")
        case .stretching:
            model.store.commitPreview("Stretch Clip")
        case .fading:
            model.store.commitPreview("Adjust Fade")
        case let .envelope(cid, idx, _, _, _):
            // Dragging a point well outside the clip removes it.
            if let (ti, ci) = model.project.locate(clip: cid), let lane = layout.lane(for: model.project.tracks[ti].id) {
                let body = geometry.clipRect(model.project.tracks[ti].clips[ci], lane: lane)
                if p.y < body.minY - 24 || p.y > body.maxY + 24 {
                    model.store.preview { proj, _ in Edit.updateClip(&proj, id: cid) { c in if c.envelope.points.indices.contains(idx) { c.envelope.points.remove(at: idx) } } }
                }
            }
            model.store.commitPreview("Edit Envelope")
        case let .label(_, _, _, _, _, moved):
            if moved { model.store.commitPreview("Move Marker") }
        case .timePoint:
            model.store.commitPreview("Edit Time Track")
        case let .drawing(state):
            endDrawing(state)
        case let .brushing(cid, tid, startTime, startHz):
            let t = geometry.t(p.x)
            if let hz = hz(atY: p.y, trackID: tid), abs(t - startTime) > 0.005 {
                addMaskStroke(cid, start: min(t, startTime), end: max(t, startTime), lowHz: min(hz, startHz), highHz: max(hz, startHz))
            }
        case let .zoomRect(startX):
            if abs(p.x - startX) < 4 {
                timeline.zoom(by: event.modifierFlags.contains(.shift) ? 0.5 : 2, anchorX: Double(p.x))
            } else {
                timeline.zoom(to: TimeRange(geometry.t(min(startX, p.x)), geometry.t(max(startX, p.x))), margin: 0)
            }
        case let .trimTool(_, _, _, moved):
            guard moved, !model.selection.isCursor else { break }
            let range = model.selection.range, ids = model.selection.trackIDs
            var n = 0
            model.edit("Trim") { p, _ in n = Edit.trimClipsTouching(&p, range: range, trackIDs: ids) }
            model.toast(n == 0 ? "Nothing to trim there" : "Trimmed \(n == 1 ? "1 clip" : "\(n) clips") · ⌘Z undoes")
            timeline.tool = .selection
        case .adjustingSelection, .resizingLane, .none:
            break
        }
    }

    // MARK: Tools

    func splitTool(at p: CGPoint, hit: LaneHit) {
        guard let lane = layout.lane(atY: p.y), let track = model.project.track(id: lane.trackID), track.kind == .audio else { return }
        let t = snap(geometry.t(p.x))
        let tracks: Set<TrackID> = model.selection.trackIDs.contains(track.id) ? model.selection.trackIDs : [track.id]
        model.edit(CommandRegistry.title("edit.split")) { proj, s in
            for i in proj.tracks.indices where tracks.contains(proj.tracks[i].id) { Edit.splitTrack(&proj.tracks[i], at: t) }
            s.setCursor(t)
        }
        // Split returns to selecting after one use (§1.4).
        timeline.tool = .selection
        model.hints.show("Split at \(timeline.timeFormat.format(t, context: model.timeContext)) · ⌘Z undoes")
    }

    func addEnvelopePoint(_ tid: TrackID, _ cid: ClipID, at p: CGPoint) -> Int? {
        guard let (ti, ci) = model.project.locate(clip: cid), let lane = layout.lane(for: tid) else { return nil }
        let track = model.project.tracks[ti]
        let clip = track.clips[ci]
        guard let wave = geometry.contentRects(track, body: geometry.clipRect(clip, lane: lane)).waveform else { return nil }
        let local = clip.localTime(at: geometry.t(p.x))
        let value = geometry.envelopeValue(atY: p.y, in: wave, zoom: track.view.verticalZoom)
        model.updateClip(cid, name: "Add Envelope Point") { c in c.envelope.insert(EnvelopePoint(time: local, value: value)) }
        baseProject = model.project
        return model.project.locate(clip: cid).flatMap { model.project.tracks[$0.track].clips[$0.clip].envelope.points.firstIndex { abs($0.time - local) < 1e-9 } }
    }

    func beginBrush(_ tid: TrackID, _ cid: ClipID, at p: CGPoint) {
        guard let hz = hz(atY: p.y, trackID: tid) else { return }
        drag = .brushing(cid, trackID: tid, startTime: geometry.t(p.x), startHz: hz)
    }

    func addMaskStroke(_ cid: ClipID, start: Double, end: Double, lowHz: Double, highHz: Double) {
        model.updateClip(cid, name: "Spectral Brush") { c in
            c.spectralMask.append(SpectralMaskStroke(startTime: c.localTime(at: start), endTime: c.localTime(at: end), lowHz: lowHz, highHz: highHz, gainDB: -30, feather: 0.15))
            c.renderCache = nil
        }
    }
}
