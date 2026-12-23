import AppKit
import SoniqueCore
import UniformTypeIdentifiers

/// An in-place text field over the lanes (label text, clip names).
@MainActor
final class InlineTextEditor: NSTextField, NSTextFieldDelegate {
    var onCommit: ((String) -> Void)?
    var onEnd: (() -> Void)?
    private var finished = false

    init(frame: NSRect, text: String) {
        super.init(frame: frame)
        stringValue = text
        font = .systemFont(ofSize: 11, weight: .medium)
        isBordered = true
        bezelStyle = .roundedBezel
        focusRingType = .default
        delegate = self
        cell?.isScrollable = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func commit() {
        guard !finished else { return }
        finished = true
        onCommit?(stringValue)
        removeFromSuperview()
        onEnd?()
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        removeFromSuperview()
        onEnd?()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) { commit(); return true }
        if selector == #selector(NSResponder.cancelOperation(_:)) { cancel(); return true }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) { commit() }
}

extension LaneInteractionView {
    func showEditor(frame: NSRect, text: String, selectAll: Bool = true, commit: @escaping (String) -> Void) {
        editor?.commit()
        let e = InlineTextEditor(frame: frame, text: text)
        e.onCommit = commit
        e.onEnd = { [weak self] in
            self?.editor = nil
            if let self { self.window?.makeFirstResponder(self) }
        }
        addSubview(e)
        editor = e
        window?.makeFirstResponder(e)
        if !selectAll, let ed = e.currentEditor() { ed.selectedRange = NSRange(location: (text as NSString).length, length: 0) }
    }

    func beginLabelEdit(_ lid: LabelID, initialText: String? = nil) {
        guard let (ti, li) = model.project.locate(label: lid), let lane = layout.lane(for: model.project.tracks[ti].id) else { return }
        let l = model.project.tracks[ti].labels[li]
        let r = geometry.labelRects(l, lane: lane).bubble
        let frame = NSRect(x: r.minX, y: r.minY - 2, width: max(r.width, 160), height: 24)
        showEditor(frame: frame, text: initialText ?? l.text, selectAll: initialText == nil) { [weak self] text in
            self?.model.renameLabel(lid, text)
            self?.model.editingLabelID = nil
        }
    }

    func beginClipRename(_ cid: ClipID) {
        guard let (ti, ci) = model.project.locate(clip: cid), let lane = layout.lane(for: model.project.tracks[ti].id) else { return }
        let c = model.project.tracks[ti].clips[ci]
        let body = geometry.clipRect(c, lane: lane)
        let frame = NSRect(x: max(body.minX, 0), y: body.minY, width: min(max(body.width, 160), 320), height: 22)
        showEditor(frame: frame, text: c.name) { [weak self] text in
            let n = text.trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty else { return }
            self?.model.updateClip(cid, name: "Rename Clip") { $0.name = n }
        }
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 { // Escape
            if case .none = drag {
                model.clearAudioSelection()
                model.timeline.tool = .selection
            } else {
                model.store.cancelPreview()
                drag = .none
            }
            return
        }
        // Type to create a label (in a selected label track).
        if !model.blocksEditing, model.settings.prefs.behaviors.typeToCreateLabel, flags.subtracting([.shift, .capsLock]).isEmpty,
           let chars = event.characters, let first = chars.unicodeScalars.first,
           CharacterSet.alphanumerics.union(.punctuationCharacters).contains(first),
           // Only while a marker track is the one selected track (T-17).
           model.selection.trackIDs.count == 1,
           model.project.tracks.contains(where: { $0.kind == .label && model.selection.trackIDs.contains($0.id) }) {
            let sel = model.selection
            model.edit("Add Marker") { p, s in
                model.editingLabelID = Edit.addLabel(&p, &s, start: sel.start, end: sel.isCursor ? nil : sel.end, text: chars)
            }
            if let id = model.editingLabelID { beginLabelEdit(id, initialText: chars) }
            return
        }
        super.keyDown(with: event)
    }

    // MARK: Drag and drop of audio files

    private func fileURLs(_ info: any NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        fileURLs(sender).isEmpty ? [] : .copy
    }

    /// While files are dragged over the lanes: a ghost clip at the drop time on the target lane, and the status
    /// line says where the audio will go (T-59).
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let p = convert(sender.draggingLocation, from: nil)
        let t = snap(geometry.t(p.x))
        timeline.hoverTime = t
        let lane = layout.lane(atY: p.y)
        let track = lane.flatMap { model.project.track(id: $0.trackID) }
        let newTrack = NSEvent.modifierFlags.contains(.option) || track?.kind != .audio
        timeline.dropPreview = newTrack ? nil : DropPreview(trackID: track?.id, time: t)
        let at = timeline.timeFormat.format(t, context: model.timeContext)
        let line = newTrack ? "Drop to add the audio on a new track at \(at)" : "Drop to add to \(track?.name ?? "the track") at \(at) · ⌥ for a new track"
        if lastDropLine != line {
            if let old = lastDropLine { model.hints.setHover(old, active: false) }
            model.hints.setHover(line, active: true)
            lastDropLine = line
        }
        area?.overlay.needsDisplay = true
        return fileURLs(sender).isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        endDropPreview()
    }

    func endDropPreview() {
        timeline.dropPreview = nil
        if let old = lastDropLine { model.hints.setHover(old, active: false) }
        lastDropLine = nil
        area?.overlay.needsDisplay = true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        endDropPreview()
        let urls = fileURLs(sender)
        guard !urls.isEmpty else { return false }
        let p = convert(sender.draggingLocation, from: nil)
        let t = snap(geometry.t(p.x))
        if let lane = layout.lane(atY: p.y), model.project.track(id: lane.trackID)?.kind == .audio {
            model.select { _, s in s.setCursor(t); s.trackIDs = [lane.trackID] }
            model.importFiles(urls, at: t, intoSelectedTrack: !NSEvent.modifierFlags.contains(.option))
        } else {
            model.importFiles(urls, at: t, intoSelectedTrack: false)
        }
        return true
    }
}
