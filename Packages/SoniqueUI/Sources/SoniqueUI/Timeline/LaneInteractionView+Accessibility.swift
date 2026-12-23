import AppKit
import SoniqueCore

extension LaneInteractionView {
    override func accessibilityChildren() -> [Any]? {
        let ids = model.project.audioTracks.flatMap(\.clips).map(\.id)
        let current = Set(ids)
        accessibleClips = accessibleClips.filter { current.contains($0.key) }
        var children: [Any] = ids.map { id in
            if let existing = accessibleClips[id] { return existing }
            let element = AccessibleTimelineClip(owner: self, id: id)
            accessibleClips[id] = element
            return element
        }
        if let editor { children.append(editor) }
        return children
    }

    @discardableResult
    func accessClip(_ id: ClipID) -> Bool {
        guard let (ti, ci) = model.project.locate(clip: id) else { return false }
        let track = model.project.tracks[ti], clip = track.clips[ci]
        selectClip(id, track: track.id, extend: false)
        timeline.reveal(clip.start, page: false)
        area?.reveal(track: track.id)
        if !model.isPlaying { model.setPlayhead(clip.start, reveal: false) }
        return true
    }

    @discardableResult
    func accessMoveClip(_ id: ClipID, trackOffset: Int) -> Bool {
        guard !model.blocksEditing, let (ti, ci) = model.project.locate(clip: id) else { return false }
        let track = model.project.tracks[ti]
        let audio = model.project.audioTracks
        guard !track.isLocked, !track.clips[ci].isLocked,
              let index = audio.firstIndex(where: { $0.id == track.id }), audio.indices.contains(index + trackOffset),
              !audio[index + trackOffset].isLocked else { return false }
        model.edit("Move Clip") { p, _ in Edit.moveClips(&p, ids: [id], by: 0, trackOffset: trackOffset) }
        return accessClip(id)
    }
}

/// Stable virtual elements let assistive clients select and edit the same clips drawn by Metal.
final class AccessibleTimelineClip: NSAccessibilityElement {
    let id: ClipID
    private let readState: @MainActor @Sendable () -> ClipAccessibilityState
    private let press: @MainActor @Sendable () -> Bool

    private struct ClipAccessibilityState: Sendable {
        var label = "Removed clip"
        var value: String?
        var selected = false
        var frame: NSRect = .zero
    }

    @MainActor init(owner: LaneInteractionView, id: ClipID) {
        self.id = id
        readState = { [weak owner] in
            guard let owner, let (ti, ci) = owner.model.project.locate(clip: id) else { return ClipAccessibilityState() }
            let track = owner.model.project.tracks[ti], clip = track.clips[ci]
            var state = ClipAccessibilityState()
            state.label = "\(clip.name), \(track.name)"
            state.value = String(format: "%.3f to %.3f seconds, %@%@", clip.start, clip.end,
                                 clip.channelCount == 1 ? "mono" : "stereo", track.isLocked || clip.isLocked ? ", locked" : "")
            state.selected = owner.model.selection.clipIDs.contains(id)
            if let window = owner.window, let lane = owner.layout.lane(for: track.id) {
                state.frame = window.convertToScreen(owner.convert(owner.geometry.clipRect(clip, lane: lane), to: nil))
            }
            return state
        }
        press = { [weak owner] in owner?.accessClip(id) ?? false }
        super.init()
        setAccessibilityElement(true)
        setAccessibilityEnabled(true)
        setAccessibilityRole(.button)
        setAccessibilityParent(owner)
        setAccessibilityIdentifier("timeline.clip.\(id.uuidString)")
        setAccessibilityHelp("Select this clip, then use Edit or Inspector. Actions can move it between tracks.")
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Move to track above", handler: { [weak owner] in owner?.accessMoveClip(id, trackOffset: -1) ?? false }),
            NSAccessibilityCustomAction(name: "Move to track below", handler: { [weak owner] in owner?.accessMoveClip(id, trackOffset: 1) ?? false }),
            NSAccessibilityCustomAction(name: "Edit clip settings", handler: { [weak owner] in
                guard let owner, owner.accessClip(id) else { return false }
                owner.model.panels.show(.inspector)
                return true
            }),
        ])
    }

    // AppKit delivers AX callbacks on the main thread, but its virtual-element API is
    // nonisolated. Capture only a Sendable callback across this explicit actor boundary.
    private var state: ClipAccessibilityState {
        let read = readState
        return MainActor.assumeIsolated { read() }
    }
    override func accessibilityLabel() -> String? { state.label }
    override func accessibilityValue() -> Any? { state.value }
    override func isAccessibilitySelected() -> Bool { state.selected }
    override func accessibilityFrame() -> NSRect { state.frame }
    override func accessibilityPerformPress() -> Bool {
        let action = press
        return MainActor.assumeIsolated { action() }
    }
}
