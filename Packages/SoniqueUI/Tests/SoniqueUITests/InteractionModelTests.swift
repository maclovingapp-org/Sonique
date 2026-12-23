import AppKit
import Foundation
import SoniqueCore
import SoniqueRender
import Testing
@testable import SoniqueUI

/// Phase 3 of the UX rebuild: every row of the tables in §1.3 (playback), §1.5 (three kinds of selection and
/// the pointer rules) and §1.6 (Delete and Silence), at the model level. Gestures go through
/// `LaneInteractionView`'s event entry points with synthetic events; nothing runs on screen.
@MainActor
@Suite(.serialized) struct InteractionModelTests {
    // MARK: Fixtures

    /// Host 0–2 s and 3–4 s ("Late"), Guest 0–4 s, 100 pt per second, a simulated transport.
    static func document() throws -> (DocumentModel, SimulatedTransport) {
        let d = try StopLosingWorkTests.twoTracks()
        // This suite exercises the Range tool. Whole-clip mode has separate drag regressions.
        d.timeline.moveClipsByDefault = false
        d.timeline.pointsPerSecond = 100
        d.timeline.scrollTime = 0
        d.timeline.visibleWidth = 1000
        let t = SimulatedTransport()
        t.onEnded = { [weak d] in d?.playbackEnded() }
        d.transport = t
        return (d, t)
    }

    /// Drives one lane view like a pointer.
    @MainActor struct Pointer {
        let lane: LaneInteractionView
        var model: DocumentModel { lane.model }

        init(_ d: DocumentModel) {
            lane = LaneInteractionView(model: d)
            lane.frame = CGRect(x: 0, y: 0, width: 1000, height: 600)
        }

        func y(_ track: Int, _ part: Part = .body) -> CGFloat {
            let l = lane.layout.lanes[track]
            switch part {
            case .title: return l.y + TimelineLayout.clipInset + 5
            case .body: return l.y + l.height / 2
            case .bottomEdge: return l.maxY - 3
            }
        }

        enum Part { case title, body, bottomEdge }

        func x(_ t: Double) -> CGFloat { CGFloat(model.timeline.x(for: t)) }

        func event(_ type: NSEvent.EventType, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                               eventNumber: 1, clickCount: clicks, pressure: 1) ?? NSEvent()
        }

        func press(_ p: CGPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) {
            lane.baseProject = model.project
            let hit = lane.geometry.hit(at: p, envelopeMode: false)
            lane.mouseDownSelectionTool(p, hit: hit, event: event(.leftMouseDown, clicks: clicks, flags: flags))
        }

        func move(_ p: CGPoint) { lane.continueDrag(to: p, event: event(.leftMouseDragged)) }

        func release(_ p: CGPoint) {
            lane.endDrag(at: p, event: event(.leftMouseUp))
            lane.drag = .none
            lane.baseProject = nil
        }

        func click(_ p: CGPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) {
            press(p, clicks: clicks, flags: flags)
            release(p)
        }

        func drag(_ from: CGPoint, _ to: CGPoint, flags: NSEvent.ModifierFlags = []) {
            press(from, flags: flags)
            move(CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2))
            move(to)
            release(to)
        }
    }

    // MARK: §1.3 Playback

    @Test func spacePlaysFromThePlayheadAndPausesWhereItIs() throws {
        let (d, t) = try Self.document()
        d.setPlayhead(1)
        d.togglePlayPause()
        #expect(t.state == .playing && t.lastPlay?.start == 1)
        #expect(d.transportStateWord == "PLAYING")
        t.advance(by: 0.5)
        d.togglePlayPause()
        #expect(t.state == .stopped)
        #expect(abs(d.playheadPosition - 1.5) < 1e-9, "The playhead stays where it paused")
        #expect(d.transportStateWord == "PAUSED")
        d.togglePlayPause()
        #expect(t.lastPlay?.start == 1.5, "Play continues from the playhead")
    }

    @Test func atTheEndPlayStopsAndTheNextPlayStartsFromTheBeginning() throws {
        let (d, t) = try Self.document()
        d.setPlayhead(3.5)
        d.play()
        t.finish(at: 4)
        #expect(abs(d.playheadPosition - d.project.duration) < 1e-9)
        #expect(d.transportStateWord == "STOPPED")
        d.togglePlayPause()
        #expect(t.lastPlay?.start == 0)
    }

    @Test func spaceDoesNotStopAtTheEndOfASelection() throws {
        let (d, t) = try Self.document()
        d.select { p, s in s.setRange(1, 2); s.trackIDs = [p.tracks[0].id] }
        d.setPlayhead(0.5)
        d.togglePlayPause()
        #expect(t.lastPlay?.start == 0.5 && t.lastPlay?.end == nil)
    }

    @Test func clickingALaneMovesThePlayheadAndClearsTheTimeSelection() throws {
        let (d, t) = try Self.document()
        let ptr = Pointer(d)
        d.select { p, s in s.setRange(1, 2); s.trackIDs = [p.tracks[0].id] }
        ptr.click(CGPoint(x: ptr.x(2.5), y: ptr.y(1)))
        #expect(d.selection.isCursor)
        #expect(abs(d.playheadPosition - 2.5) < 0.02)
        #expect(d.selection.trackIDs == [d.project.tracks[1].id], "The clicked track becomes the selected track")
        // While playing, playback jumps there and continues.
        d.play()
        ptr.click(CGPoint(x: ptr.x(0.5), y: ptr.y(0)))
        #expect(t.state == .playing && abs(t.time - 0.5) < 0.02)
    }

    @Test func draggingInALaneMakesATimeSelectionAndPutsThePlayheadAtItsStart() throws {
        let (d, _) = try Self.document()
        let ptr = Pointer(d)
        d.setPlayhead(3)
        ptr.drag(CGPoint(x: ptr.x(1.5), y: ptr.y(0)), CGPoint(x: ptr.x(0.5), y: ptr.y(1)))
        #expect(abs(d.selection.start - 0.5) < 0.02 && abs(d.selection.end - 1.5) < 0.02)
        #expect(d.selection.trackIDs == Set(d.project.tracks.map(\.id)), "Dragging across lanes adds those tracks")
        #expect(abs(d.playheadPosition - d.selection.start) < 1e-9)
    }

    @Test func theRulerMovesOnlyThePlayhead() throws {
        let (d, _) = try Self.document()
        d.select { p, s in s.setRange(1, 2); s.trackIDs = [p.tracks[0].id] }
        let before = d.selection
        d.seek(to: 0.25) // what a ruler or overview click does
        #expect(d.selection == before, "Ruler clicks keep the selection")
        #expect(d.playheadPosition == 0.25)
    }

    @Test func goToStartAndEnd() throws {
        let (d, _) = try Self.document()
        d.setPlayhead(2)
        AppController.shared.run("transport.skipStart", document: d)
        #expect(d.playheadPosition == 0)
        AppController.shared.run("transport.skipEnd", document: d)
        #expect(d.playheadPosition == d.project.duration)
        #expect(Keymap.sonique.shortcuts["transport.skipStart"]?.key == "return")
    }

    @Test func arrowsStepThePlayheadAndShiftArrowsMoveTheActiveEdge() throws {
        let (d, _) = try Self.document()
        d.setPlayhead(2)
        d.navigate(direction: 1, extend: false)
        #expect(d.playheadPosition > 2)
        d.select { p, s in s.setRange(1, 2); s.trackIDs = [p.tracks[0].id] }
        d.activeSelectionEdgeIsStart = false
        d.navigate(direction: 1, extend: true)
        #expect(d.selection.end > 2 && d.selection.start == 1, "⇧→ grows from the end")
        d.navigate(direction: -1, extend: true)
        d.navigate(direction: -1, extend: true)
        #expect(d.selection.end < 2 + 1e-9 && d.selection.start == 1, "⇧← shrinks from the same edge (T-49)")
    }

    @Test func playSelectionPutsThePlayheadBackAtTheSelectionStart() throws {
        let (d, t) = try Self.document()
        d.select { p, s in s.setRange(1, 2); s.trackIDs = [p.tracks[0].id] }
        d.setPlayhead(3)
        AppController.shared.run("transport.playSelection", document: d)
        #expect(t.lastPlay?.start == 1 && t.lastPlay?.end == 2)
        t.finish(at: 2)
        #expect(d.playheadPosition == 1)
    }

    @Test func stopAndGoBackReturnsToWherePlaybackStarted() throws {
        let (d, t) = try Self.document()
        d.setPlayhead(0.75)
        d.play()
        t.advance(by: 1)
        AppController.shared.run("transport.stopGoBack", document: d)
        #expect(t.state == .stopped && d.playheadPosition == 0.75)
    }

    @Test func recordAtThePlayheadIntoTheTargetThenStopKeepsAndSelectsTheTake() async throws {
        let (d, _) = try Self.document()
        d.recorder = SimulatedRecorder(blocks: d.store.blocks, project: { d.project }, duration: 1.5)
        let guest = d.project.tracks[1].id
        d.setRecordTarget(guest)
        d.setPlayhead(5)
        #expect(d.recordTargetName == "Guest")
        d.record()
        try await Task.sleep(for: .milliseconds(20))
        #expect(d.transportStateWord == "RECORDING")
        d.togglePlayPause() // Space stops a recording
        let take = try #require(d.project.track(id: guest)?.clips.first { abs($0.start - 5) < 1e-6 })
        #expect(abs(take.duration - 1.5) < 0.01)
        #expect(abs(d.selection.start - 5) < 1e-6 && abs(d.selection.end - 6.5) < 0.01 && d.selection.trackIDs == [guest])
        #expect(abs(d.playheadPosition - 6.5) < 0.01, "The playhead is at the take's end")
    }

    @Test func theRecordTargetFollowsOneRule() throws {
        let (d, _) = try Self.document()
        let host = d.project.tracks[0].id, guest = d.project.tracks[1].id
        // Nothing armed, nothing selected, every track has audio: a new track.
        d.select { _, s in s.trackIDs = [] }
        #expect(d.recordTargetName == nil)
        // The single selected audio track.
        d.select { _, s in s.trackIDs = [guest] }
        #expect(d.recordTargetName == "Guest")
        // Two selected: not "the single selected track"; a new track.
        d.select { _, s in s.trackIDs = [host, guest] }
        #expect(d.recordTargetName == nil)
        // The first audio track with no audio.
        d.addTrack(.audio)
        #expect(d.recordTargetName == d.project.tracks.last?.name)
        // Armed wins over everything.
        d.setRecordTarget(host)
        #expect(d.recordTargetName == "Host")
    }

    @Test func loopFollowsTheSelectionOrTheWholeProject() throws {
        let (d, t) = try Self.document()
        // On with a selection: the loop region becomes the selection.
        d.select { p, s in s.setRange(1, 2); s.trackIDs = [p.tracks[0].id] }
        d.setPlayhead(1.25)
        d.toggleLooping()
        #expect(d.project.loopRegion == TimeRange(1, 2))
        d.play()
        #expect(t.lastPlay?.loop == TimeRange(1, 2) && t.lastPlay?.start == 1.25, "Inside the loop it loops from the playhead")
        d.stop()
        // Outside the loop Space plays from the playhead and the status line says the loop is on.
        d.setPlayhead(3)
        #expect(d.loopIsOnOutsidePlayhead)
        d.play()
        #expect(t.lastPlay?.loop == nil && t.lastPlay?.start == 3)
        d.stop()
        // Off and on again with no selection and no region: the whole project loops (D-24).
        d.store.updateWithoutUndo { $0.loopRegion = nil; $0.isLooping = false }
        d.clearAudioSelection()
        d.toggleLooping()
        d.setPlayhead(0.5)
        d.play()
        #expect(t.lastPlay?.loop == TimeRange(0, d.project.duration))
    }

    // MARK: §1.5 Three kinds of selection

    @Test func selectingClipsMakesTheirTrackAndRangeTheActionTarget() throws {
        let (d, _) = try Self.document()
        let ptr = Pointer(d)
        d.select { p, s in s.setRange(1, 1.5); s.trackIDs = [p.tracks[1].id] }
        ptr.click(CGPoint(x: ptr.x(3.5), y: ptr.y(0, .title)))
        #expect(d.selection.clipIDs == [d.project.tracks[0].clips[1].id])
        #expect(d.selection.start == 3 && d.selection.end == 4)
        #expect(d.selection.trackIDs == [d.project.tracks[0].id])
        // ⌘-click adds to the clip selection.
        ptr.click(CGPoint(x: ptr.x(0.5), y: ptr.y(0, .title)), flags: .command)
        #expect(d.selection.clipIDs.count == 2)
        // A new time selection clears the object selection.
        ptr.drag(CGPoint(x: ptr.x(0.2), y: ptr.y(1)), CGPoint(x: ptr.x(0.6), y: ptr.y(1)))
        #expect(d.selection.clipIDs.isEmpty && !d.selection.isCursor)
    }

    @Test func shiftClickExtendsAndDoubleClickSelectsTheWholeClip() throws {
        let (d, _) = try Self.document()
        let ptr = Pointer(d)
        d.select { p, s in s.setRange(1, 1.5); s.trackIDs = [p.tracks[1].id] }
        ptr.click(CGPoint(x: ptr.x(2.5), y: ptr.y(1)), flags: .shift)
        #expect(abs(d.selection.start - 1) < 1e-9 && abs(d.selection.end - 2.5) < 0.02)
        ptr.click(CGPoint(x: ptr.x(3.5), y: ptr.y(0)), clicks: 2)
        #expect(abs(d.selection.start - 3) < 1e-6 && abs(d.selection.end - 4) < 1e-6)
    }

    @Test func commandDragOnTheWaveformMovesTheClip() throws {
        let (d, _) = try Self.document()
        let ptr = Pointer(d)
        ptr.drag(CGPoint(x: ptr.x(3.5), y: ptr.y(0)), CGPoint(x: ptr.x(4.5), y: ptr.y(0)), flags: .command)
        let late = try #require(d.project.tracks[0].clips.first { $0.name == "Late" })
        #expect(abs(late.start - 4) < 0.05)
        #expect(d.store.history.currentEntry.name == "Move Clip")
    }

    @Test func aShakyClickMovesNothing() throws {
        let (d, _) = try Self.document()
        let ptr = Pointer(d)
        let before = d.project
        let title = CGPoint(x: ptr.x(3.5), y: ptr.y(0, .title))
        ptr.press(title)
        ptr.move(CGPoint(x: title.x + 2, y: title.y + 1))
        ptr.release(CGPoint(x: title.x + 2, y: title.y + 1))
        #expect(d.project == before, "Below 4 pt a press is a click (T-06)")
        let body = CGPoint(x: ptr.x(1), y: ptr.y(1))
        ptr.press(body)
        ptr.move(CGPoint(x: body.x + 3, y: body.y))
        ptr.release(CGPoint(x: body.x + 3, y: body.y))
        #expect(d.selection.isCursor, "A jittery click is a click, not a tiny selection")
    }

    @Test func edgeDragTrimsAndOptionDragStretches() throws {
        let (d, _) = try Self.document()
        let ptr = Pointer(d)
        // Plain drag on the lower half of the right edge trims (T-07).
        let edge = CGPoint(x: ptr.x(4) - 2, y: ptr.y(0) + 20)
        ptr.drag(edge, CGPoint(x: ptr.x(3.6), y: edge.y))
        var late = try #require(d.project.tracks[0].clips.first { $0.name == "Late" })
        #expect(abs(late.end - 3.6) < 0.05 && late.speed == 1)
        // ⌥-drag stretches.
        let edge2 = CGPoint(x: ptr.x(late.end) - 2, y: ptr.y(0))
        ptr.drag(edge2, CGPoint(x: ptr.x(4.2), y: edge2.y), flags: .option)
        late = try #require(d.project.tracks[0].clips.first { $0.name == "Late" })
        #expect(abs(late.end - 4.2) < 0.06)
        #expect(d.store.history.currentEntry.name == "Stretch Clip")
    }

    @Test func fadeHandlesAreLiveOnlyWhenDrawn() throws {
        let (d, _) = try Self.document()
        let ptr = Pointer(d)
        let clip = d.project.tracks[1].clips[0]
        let lane = ptr.lane.layout.lanes[1]
        let hh = ptr.lane.geometry.headerHeight(d.project.tracks[1])
        let handle = CGPoint(x: ptr.x(clip.start), y: lane.y + TimelineLayout.clipInset + hh + 6)
        guard case .fadeHandle = ptr.lane.geometry.hit(at: handle, envelopeMode: false) else {
            // Not hovered or selected: no invisible handle.
            d.timeline.hoverClipID = clip.id
            guard case .fadeHandle = ptr.lane.geometry.hit(at: handle, envelopeMode: false) else { Issue.record("Drawn handles must be live"); return }
            return
        }
        Issue.record("Undrawn fade handles must not be live (T-12)")
    }

    @Test func theBottomEightPointsResizeAndDoubleClickRestores() throws {
        let (d, _) = try Self.document()
        let ptr = Pointer(d)
        let p = CGPoint(x: ptr.x(1), y: ptr.y(0, .bottomEdge))
        guard case .laneResize = ptr.lane.geometry.hit(at: p, envelopeMode: false) else { Issue.record("Bottom 8 pt resizes (T-22)"); return }
        ptr.drag(p, CGPoint(x: p.x, y: p.y + 40))
        #expect(!d.project.viewState.autoTrackHeights)
        let p2 = CGPoint(x: p.x, y: ptr.y(0, .bottomEdge))
        ptr.press(p2, clicks: 2)
        ptr.release(p2)
        #expect(d.project.viewState.autoTrackHeights)
    }

    @Test func rightClickInsideASelectionKeepsItAndOffersTheSelectionMenu() throws {
        let (d, _) = try Self.document()
        let ptr = Pointer(d)
        d.select { p, s in s.setRange(0.5, 1.5); s.trackIDs = [p.tracks[0].id] }
        let before = d.selection
        let menu = try #require(ptr.lane.contextMenu(at: CGPoint(x: ptr.x(1), y: ptr.y(0))))
        #expect(d.selection == before, "T-03: the selection is kept")
        let titles = menu.items.map(\.title)
        for t in ["Cut", "Copy", "Delete", "Silence Selection", "Trim to Selection", "Split", "Fade In", "Fade Out", "Effects…"] {
            #expect(titles.contains(t), "\(t)")
        }
        // On a clip outside the selection: the clip menu.
        let clipMenu = try #require(ptr.lane.contextMenu(at: CGPoint(x: ptr.x(3.5), y: ptr.y(0))))
        #expect(clipMenu.items.contains { $0.title == "Delete Clip" })
    }

    // MARK: §1.6 Delete removes time, Silence removes sound

    @Test func deleteRemovesTimeOnEveryTrackAndSaysSo() throws {
        let (d, _) = try Self.document()
        d.select { p, s in s.setRange(1, 1.5); s.trackIDs = [p.tracks[0].id] }
        AppController.shared.run("edit.delete", document: d)
        #expect(abs(d.project.tracks[1].clips[0].duration - 3.5) < 1e-6, "Guest lost the same stretch")
        #expect(d.project.tracks[0].clips.contains { $0.name == "Late" && abs($0.start - 2.5) < 1e-6 })
        #expect(d.hints.message?.hasPrefix("Deleted 0.50 s from all tracks") == true)
    }

    @Test func silenceAndLeaveGapMoveNothing() throws {
        let (d, _) = try Self.document()
        d.select { p, s in s.setRange(1, 1.5); s.trackIDs = [p.tracks[0].id] }
        AppController.shared.run("edit.silence", document: d)
        #expect(d.project.tracks[0].clips.contains { $0.name == "Late" && $0.start == 3 })
        #expect(d.project.duration == 4)
        AppController.shared.run("edit.splitDelete", document: d)
        #expect(d.project.tracks[0].clips.contains { $0.name == "Late" && $0.start == 3 })
        #expect(Keymap.sonique.shortcuts["edit.silence"]?.displayString == "⇧⌫")
        #expect(Keymap.sonique.shortcuts["edit.splitDelete"]?.displayString == "⌥⌫")
    }

    @Test func deleteOnAllTracksIgnoresTheSyncSetting() throws {
        let (d, _) = try Self.document()
        d.settings.prefs.behaviors.edit.syncLock = false
        d.select { p, s in s.setRange(1, 1.5); s.trackIDs = [p.tracks[0].id] }
        AppController.shared.run("edit.rippleDelete", document: d)
        #expect(abs(d.project.tracks[1].clips[0].duration - 3.5) < 1e-6)
    }

    @Test func aLockedTrackIsNeverChangedAndTheSelectionStays() throws {
        let (d, _) = try Self.document()
        d.setTrackFlag(d.project.tracks[0].id) { $0.isLocked = true }
        d.select { p, s in s.setRange(1, 1.5); s.trackIDs = [p.tracks[0].id] }
        let before = (d.project, d.selection, d.store.history.currentEntry.name)
        d.settings.prefs.behaviors.edit.syncLock = false
        AppController.shared.run("edit.delete", document: d)
        #expect(d.project == before.0 && d.selection == before.1 && d.store.history.currentEntry.name == before.2, "T-10")
    }

    @Test func withNoTimeSelectionSplitActsAtThePlayhead() throws {
        let (d, _) = try Self.document()
        d.select { p, s in s.setCursor(0.2); s.trackIDs = [p.tracks[1].id] }
        d.setPlayhead(1.25)
        AppController.shared.run("edit.split", document: d)
        #expect(d.project.tracks[1].clips.contains { abs($0.start - 1.25) < 1e-6 })
    }

    @Test func splitAndTrimToolsReturnToSelectAfterOneUse() throws {
        let (d, _) = try Self.document()
        let ptr = Pointer(d)
        d.timeline.tool = .split
        ptr.lane.splitTool(at: CGPoint(x: ptr.x(1), y: ptr.y(1)), hit: .none)
        #expect(d.timeline.tool == .selection)
    }
}
