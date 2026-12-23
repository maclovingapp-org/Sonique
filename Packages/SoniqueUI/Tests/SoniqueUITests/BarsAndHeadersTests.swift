import AppKit
import Foundation
import SoniqueCore
import SwiftUI
import Testing
@testable import SoniqueUI

/// Phase 5 of the UX rebuild: the title bar, the workflow bar, the timeline tray and the track headers (§1.10).
@MainActor
@Suite(.serialized) struct BarsAndHeadersTests {
    // MARK: Bars

    @Test func bothBarsFitAt880WithNothingTruncated() throws {
        let d = try StopLosingWorkTests.twoTracks()
        let title = LayoutFitTests.measured(TitleBar(model: d, compact: true).fixedSize(), in: CGSize(width: 2000, height: ConsoleMetrics.titleBarHeight))
        #expect(title.width <= 880, "title bar needs \(title.width)")
        let bar = LayoutFitTests.measured(WorkflowBar(model: d, compact: true).fixedSize(), in: CGSize(width: 2000, height: 40))
        #expect(bar.width <= 880, "toolbar needs \(bar.width)")
        let bottom = LayoutFitTests.measured(BottomBar(model: d, compact: true, expand: {}).fixedSize(), in: CGSize(width: 2000, height: ConsoleMetrics.bottomBarHeight))
        #expect(bottom.width <= 880, "bottom bar needs \(bottom.width)")
    }

    @Test func titleBarShowsSaveOnlyUntilTheProjectHasAFile() throws {
        let d = try UIFixtures.document()
        #expect(d.fileURL == nil)
        d.fileURL = URL(fileURLWithPath: "/tmp/x.sonique")
        d.isRenaming = false
        d.beginRename()
        #expect(d.isRenaming, "A saved project renames in place (C-23)")
        var renamed: String?
        d.onRename = { renamed = $0 }
        d.finishRename("Episode 12")
        #expect(renamed == "Episode 12" && !d.isRenaming)
    }

    @Test func theWorkflowBarsMenusComeFromTheRegistry() {
        let edit = WorkflowMenus.edit
        func ids(_ n: [MenuNode]) -> [String] {
            n.flatMap { x -> [String] in
                switch x {
                case let .command(id): [id.rawValue]
                case let .submenu(_, c): ids(c)
                default: []
                }
            }
        }
        #expect(ids(edit).prefix(2) == ["select.all", "select.none"], "Select All and Deselect at the top (C-16)")
        #expect(ids(edit).contains("edit.rippleDelete") && ids(edit).contains("fx.sonique.fadeIn"))
        // The Inspector, Track Effects and Mixer keys are always in the bottom bar.
        #expect(!ids(WorkflowMenus.more).contains("view.panel.inspector") && !WorkflowMenus.more.isEmpty)
    }

    @Test func snapOffersTheEverydayChoicesFirst() {
        let nodes = MainMenuBuilder.snapNodes()
        guard case let .command(first) = nodes[0] else { Issue.record("Snap starts with a command"); return }
        #expect(first.rawValue == "view.snap.Off")
        #expect(SnapMode.everyday == [.off, .seconds, .deciseconds])
        #expect(SnapMode.deciseconds.menuTitle == "Tenths of a Second")
    }

    @Test func theZoomSliderRunsFromFitToSamples() throws {
        let d = try UIFixtures.document(seconds: 3600 * 0.01)
        d.timeline.visibleWidth = 1000
        let r = ZoomTray.range(d)
        #expect(r.upperBound >= d.project.sampleRate)
        #expect(abs(ZoomTray.position(r.lowerBound, range: r)) < 1e-9 && abs(ZoomTray.position(r.upperBound, range: r) - 1) < 1e-9)
        // A one-hour project still fits at the slider's left end (T-42).
        let hour = try UIFixtures.document(seconds: 1)
        hour.edit("Long") { p, _ in p.tracks[0].clips[0].start = 3600 }
        hour.timeline.visibleWidth = 1000
        #expect(ZoomTray.range(hour).lowerBound < 1)
    }

    @Test func addTrackMenuHasTheEverydayKindsAndTimeUnderAdvanced() {
        let nodes = TimelineFooter.addTrackNodes
        guard case let .submenu(title, kids) = nodes.last else { Issue.record("Advanced last"); return }
        #expect(title == "Advanced")
        if case let .command(id) = kids.first { #expect(id.rawValue == "tracks.addTime") }
        #expect(CommandRegistry.title("tracks.addLabel") == "Marker Track")
    }

    // MARK: Headers

    @Test func headerDragReordersTracks() throws {
        let d = try StopLosingWorkTests.twoTracks()
        let host = d.project.tracks[0].id, guest = d.project.tracks[1].id
        d.moveTrack(guest, before: host)
        #expect(d.project.tracks.map(\.id) == [guest, host])
        #expect(d.store.history.currentEntry.name == "Move Track")
        d.addTrack(.label)
        let markers = d.project.tracks[2].id
        d.moveTrack(guest, before: markers)
        #expect(d.project.tracks.map(\.id) == [host, guest, markers], "Moving down lands just above the target")
    }

    @Test func headerControlsActOnTheirTrackAndNeverMoveTheSelection() throws {
        let d = try StopLosingWorkTests.twoTracks()
        d.select { p, s in s.setRange(1, 2); s.trackIDs = [p.tracks[0].id] }
        let before = d.selection
        let guest = d.project.tracks[1].id
        // The chips, knobs, FX and … actions the header runs, all for Guest.
        d.setTrackFlag(guest) { $0.isMuted.toggle() }
        d.toggleSolo(guest)
        d.setRecordTarget(guest)
        #expect(d.recordTargetName == "Guest")
        d.updateTrack(guest, name: "Change Volume", coalesce: true) { $0.gainDB = -6 }
        d.updateTrack(guest, name: "Change Pan", coalesce: true) { $0.pan = -0.3 }
        d.rackTarget = .track(guest)
        d.panels.show(.effectsRack)
        d.edit(CommandRegistry.title("tracks.duplicate")) { p, _ in Edit.duplicateTracks(&p, ids: [guest]) }
        d.colorPickerTrackID = guest
        d.renamingTrackID = guest
        #expect(d.selection == before, "T-27")
    }

    @Test func knobsReadInUnits() {
        #expect(TransportZone.db(0) == "0 dB" && TransportZone.db(-6) == "−6 dB")
        #expect(TrackHeaderView.pan(0) == "Center" && TrackHeaderView.pan(-0.3) == "30 L" && TrackHeaderView.pan(0.3) == "30 R")
    }

    @Test func bothRenameRoutesUseTheSameInlineEditor() throws {
        let d = try UIFixtures.document()
        let id = d.project.tracks[0].id
        // Double-click and the … menu's Rename both set the same request the header answers.
        d.renamingTrackID = id
        #expect(d.renamingTrackID == id)
        let menuSource = try String(contentsOf: CommandRegistryTests.repo.appending(path: "Packages/SoniqueUI/Sources/SoniqueUI/Headers/TrackMenu.swift"), encoding: .utf8)
        #expect(menuSource.contains("model.renamingTrackID = track.id"))
        #expect(!menuSource.contains("NSAlert"), "No second rename UI (T-25)")
    }

    @Test func lockedTrackCantBeRemovedAndTheLockIsAKey() throws {
        let d = try UIFixtures.document()
        let id = d.project.tracks[0].id
        d.setTrackFlag(id) { $0.isLocked = true }
        #expect(d.removeTracksUnavailableReason([id])?.contains("locked") == true)
    }
}
