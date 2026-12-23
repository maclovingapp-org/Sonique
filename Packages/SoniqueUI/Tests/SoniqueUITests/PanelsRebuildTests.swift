import AppKit
import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueUI

/// Phase 6 of the UX rebuild: the panel system and the everyday panels (§1.10, P-01 to P-57).
@MainActor
@Suite(.serialized) struct PanelsRebuildTests {
    // MARK: Layout

    /// P-03: open panels, the front tabs and the dock sizes are saved with the project and come back.
    @Test func layoutRoundTripsThroughSaveAndReopen() throws {
        let d = try StopLosingWorkTests.twoTracks()
        d.panels.show(.mixer)
        d.panels.show(.labels)
        d.panels.show(.inspector)
        d.panels.show(.contrast)
        d.panels.move(.contrast, to: .floating)
        d.panels.floatingFrames[.contrast] = CGRect(x: 40, y: 60, width: 300, height: 220)
        d.panels.trailingWidth = 380
        d.panels.bottomHeight = 260
        d.captureViewState()
        let url = FileManager.default.temporaryDirectory.appending(path: "Panels-\(UUID()).sonique")
        defer { try? FileManager.default.removeItem(at: url) }
        try ProjectPackage.write(project: d.project, history: nil, thumbnailPNG: nil, store: d.store.blocks, to: url,
                                 manifest: ProjectManifest(project: d.project, appVersion: "1.2.0", appBuild: "1", created: Date()))
        let loaded = try ProjectPackage.read(from: url)
        let back = DocumentModel(store: ProjectStore(project: loaded.project, blocks: d.store.blocks),
                                 settings: AppSettings(defaults: UserDefaults(suiteName: "Panels-\(UUID())") ?? .standard), startEngine: false)
        #expect(back.panels.visible == [.mixer, .labels, .inspector, .contrast])
        #expect(back.panels.trailingSelection == .inspector && back.panels.bottomSelection == .mixer)
        #expect(back.panels.trailingWidth == 380 && back.panels.bottomHeight == 260)
        #expect(back.panels.dock(of: .contrast) == .floating)
        #expect(back.panels.floatingFrames[.contrast] == CGRect(x: 40, y: 60, width: 300, height: 220))
    }

    /// Projects from 1.1.1 have no layout and open with no panels; names from a newer version are skipped.
    @Test func olderAndNewerLayoutsOpen() throws {
        let old = try JSONDecoder().decode(ProjectViewState.self, from: Data(#"{"pointsPerSecond":100,"cursor":2}"#.utf8))
        #expect(old.panels == nil)
        let newer = SavedPanelLayout(visible: ["mixer", "hologram"], docks: ["mixer": "floating", "hologram": "trailing"], sideWidth: 9999)
        let l = PanelLayout(saved: newer)
        #expect(l.visible == [.mixer])
        #expect(l.dock(of: .mixer) == .bottom, "Everyday panels keep their dock (P-10)")
        #expect(l.trailingWidth == 480)
    }

    /// P-10: everyday panels cannot be moved; advanced ones can.
    @Test func onlyAdvancedPanelsMove() {
        var l = PanelLayout()
        l.move(.loudness, to: .floating)
        #expect(l.dock(of: .loudness) == .trailing && !l.isVisible(.loudness))
        l.move(.meters, to: .bottom)
        #expect(l.dock(of: .meters) == .bottom && l.isInFront(.meters))
        #expect(PanelKind.everyday.allSatisfy { !$0.canMove })
    }

    /// P-06, P-07: one drawer at a time; Esc or a click hides it and keeps its tabs; the key brings it back.
    @Test func drawersOpenOneAtATimeAndKeepTheirTabs() {
        var l = PanelLayout()
        l.drawerDocks = [.trailing, .bottom]
        l.show(.inspector)
        l.show(.history)
        l.show(.mixer)
        #expect(l.collapsed == [.trailing], "Opening the bottom drawer hides the side one")
        #expect(!l.isInFront(.inspector) && l.isInFront(.mixer))
        l.toggle(.history)
        #expect(l.isInFront(.history) && l.collapsed == [.bottom], "A key on a hidden drawer shows it")
        let closed = l.collapseDrawers()
        #expect(closed)
        #expect(l.trailingPanels == [.inspector, .history], "Esc keeps the tabs (P-07)")
        let again = l.collapseDrawers()
        #expect(!again, "Nothing left to close")
        // Docked (wide enough): collapsing does nothing.
        var docked = PanelLayout()
        docked.show(.inspector)
        let dockedClosed = docked.collapseDrawers()
        #expect(!dockedClosed && docked.isInFront(.inspector))
    }

    /// P-02: the bottom dock becomes a drawer when it would get under 180 pt, not at a fixed 700.
    @Test func bottomDrawerFollowsTheSpace() {
        #expect(!ConsoleMetrics(windowSize: CGSize(width: 1200, height: 700)).bottomPanelsAsDrawer)
        #expect(ConsoleMetrics(windowSize: CGSize(width: 1200, height: 640)).bottomPanelsAsDrawer)
        #expect(ConsoleMetrics(windowSize: CGSize(width: 880, height: 600)).bottomPanelsAsDrawer)
        let m = ConsoleMetrics(windowSize: ConsoleMetrics.defaultWindow)
        #expect(m.bottomDockMaxHeight > ConsoleMetrics.bottomDockMinHeight, "There is something to resize at 1200×760")
    }

    /// P-08: dragging a size does not change what the window animates on.
    @Test func resizingDoesNotAnimateTheWindow() {
        var l = PanelLayout()
        l.show(.mixer)
        let key = l.animationKey
        l.bottomHeight = 300
        l.trailingWidth = 400
        #expect(l.animationKey == key)
        l.show(.inspector)
        #expect(l.animationKey != key)
    }

    // MARK: Track Effects

    /// P-15, P-20: an FX key shows that chain without touching the selection; a new selection takes over
    /// again unless the pin is on.
    @Test func trackEffectsFollowTheSelectionUnlessPinned() throws {
        let d = try StopLosingWorkTests.twoTracks()
        let host = d.project.tracks[0].id, guest = d.project.tracks[1].id
        d.select { _, s in s.trackIDs = [host] }
        #expect(d.currentRackTarget == .track(host))
        let before = d.selection
        d.showTrackEffects(.track(guest))
        #expect(d.selection == before && d.currentRackTarget == .track(guest) && d.panels.isInFront(.effectsRack))
        d.select { _, s in s.trackIDs = [host, guest] }
        #expect(d.currentRackTarget == .track(host), "A new selection takes over again (P-20)")
        d.rackTarget = .track(guest)
        d.rackPinned = true
        d.select { _, s in s.trackIDs = [host] }
        #expect(d.currentRackTarget == .track(guest), "Pinned")
    }

    /// P-21: a pinned track that is removed falls back to the selection; adding an effect still lands.
    @Test func trackEffectsSurviveTrackDeletion() throws {
        let d = try StopLosingWorkTests.twoTracks()
        let host = d.project.tracks[0].id, guest = d.project.tracks[1].id
        d.rackTarget = .track(guest)
        d.rackPinned = true
        d.edit("Remove") { p, s in p.tracks.removeAll { $0.id == guest }; s.trackIDs = [host] }
        #expect(d.currentRackTarget == .track(host))
        d.select { _, s in s.trackIDs = [] }
        #expect(d.currentRackTarget == .master)
        let fx = try #require(EffectRegistry.realtimeEffects.first)
        d.addRackEffect(fx.id, parameters: fx.defaultParameters)
        #expect(d.project.masterEffects.count == 1, "Added to the Master, not to a dead chain")
        #expect(d.rackTargetName(.master) == "Master")
    }

    /// P-23: turning a chain off is undoable, and the FX key says so.
    @Test func bypassIsAnUndoStep() throws {
        let d = try StopLosingWorkTests.twoTracks()
        let host = d.project.tracks[0].id
        let fx = try #require(EffectRegistry.realtimeEffects.first)
        d.addRackEffect(fx.id, parameters: fx.defaultParameters, target: .track(host))
        d.setRackBypassed(.track(host), true)
        #expect(d.rackIsBypassed(.track(host)))
        #expect(FXBadge.text(count: 1, bypassed: true) == "FX Off" && FXBadge.text(count: 2, bypassed: false) == "FX 2")
        d.store.undo()
        #expect(!d.rackIsBypassed(.track(host)))
    }

    /// P-25: an effect added from Add Effect opens its settings at once.
    @Test func addingAnEffectOpensItsSettings() throws {
        let d = try StopLosingWorkTests.twoTracks()
        let fx = try #require(EffectRegistry.realtimeEffects.first { !$0.params.isEmpty })
        d.addRackEffect(fx.id, parameters: fx.defaultParameters, target: .master, openSettings: true)
        #expect(d.sheet == .effect(id: fx.id, mode: .editRack))
        // Scripts add without a sheet.
        d.sheet = nil
        d.addRackEffect(fx.id, parameters: fx.defaultParameters, target: .master)
        #expect(d.sheet == nil)
    }

    // MARK: Inspector

    /// P-11: one drag of Clip Volume is one undo step.
    @Test func clipVolumeDragIsOneUndoStep() throws {
        let d = try UIFixtures.document()
        let clip = d.project.tracks[0].clips[0].id
        let steps = d.store.history.entries.count
        for v in stride(from: -0.5, through: -12, by: -0.5) {
            d.updateClip(clip, name: "Clip Volume", coalesce: true) { $0.gainDB = v }
        }
        #expect(d.store.history.entries.count == steps + 1)
        #expect(d.project.tracks[0].clips[0].gainDB == -12)
    }

    /// Inspector ▸ Selection types exact times; with no selection Start moves the playhead.
    @Test func selectionFieldsSetExactTimes() throws {
        let d = try StopLosingWorkTests.twoTracks()
        d.setTimeSelection(start: 1.25)
        #expect(d.selection.isCursor && d.playheadPosition == 1.25)
        d.setTimeSelection(end: 2)
        #expect(d.selection.start == 1.25 && d.selection.end == 2 && !d.selection.trackIDs.isEmpty)
        d.setTimeSelection(length: 0.5)
        #expect(d.selection.end == 1.75)
        d.setTimeSelection(start: 1.5)
        #expect(d.selection.start == 1.5 && d.selection.end == 1.75, "Start keeps the end")
    }

    /// P-27: the Inspector shows the clip a time selection is inside, when there is exactly one.
    @Test func inspectorShowsTheClipUnderTheSelection() throws {
        let d = try StopLosingWorkTests.twoTracks()
        let host = d.project.tracks[0]
        d.select { _, s in s.setRange(0.5, 1); s.trackIDs = [host.id] }
        #expect(d.inspectedClipID == host.clips[0].id)
        d.select { p, s in s.setRange(0.5, 1); s.trackIDs = Set(p.tracks.map(\.id)) }
        #expect(d.inspectedClipID == nil, "Two clips: none is guessed")
    }

    /// P-28: changing the project's sample rate asks first.
    @Test func projectSampleRateAsksFirst() throws {
        let d = try UIFixtures.document()
        var asked = 0
        d.confirm = { _ in asked += 1; return false }
        d.confirmProjectRate(44_100)
        #expect(asked == 1 && d.project.sampleRate == 48_000)
        d.confirm = { _ in true }
        d.confirmProjectRate(44_100)
        #expect(d.project.sampleRate == 44_100)
    }

    // MARK: Markers

    /// P-33, P-34: clicking a marker goes there and selects its audio on every track; the row is
    /// highlighted from the timeline's selection.
    @Test func clickingAMarkerSelectsItsAudio() throws {
        let d = try StopLosingWorkTests.twoTracks()
        d.select { p, s in s.setRange(1, 2); s.trackIDs = [p.tracks[0].id] }
        d.addMarker()
        let label = try #require(d.project.tracks.first { $0.kind == .label }?.labels.first)
        d.selectNone()
        d.goToMarker(label.id)
        #expect(d.selection.start == 1 && d.selection.end == 2)
        #expect(d.selection.trackIDs == Set(d.project.audioTracks.map(\.id)))
        #expect(d.playheadPosition == 1)
        #expect(d.isCurrentMarker(label))
        d.select { _, s in s.setRange(0, 0.5) }
        #expect(!d.isCurrentMarker(label))
        d.deleteMarkers([label.id])
        #expect(d.project.tracks.allSatisfy { $0.labels.isEmpty })
    }

    // MARK: Loudness

    @Test func loudnessVerdictInPlainWords() {
        #expect(LoudnessPanel.verdict(-16.4, target: -16).words == "On target")
        #expect(LoudnessPanel.verdict(-13.9, target: -16).words == "2.1 LU too loud")
        #expect(LoudnessPanel.verdict(-19, target: -16).words == "3.0 LU too quiet")
    }

    /// P-39: Measure Whole Project measures without playing; Match to Target moves the master volume; an
    /// edit makes the result out of date.
    @Test func measureWholeProjectAndMatchToTarget() async throws {
        let d = try UIFixtures.document(seconds: 6, amplitude: 0.1)
        d.measureWholeProjectLoudness()
        try await UIFixtures.waitForIdle(d)
        while d.panelState.isMeasuringLoudness { try await Task.sleep(for: .milliseconds(20)) }
        let r = try #require(d.currentProjectLoudness)
        #expect(LoudnessReadoutView.measured(r.integrated))
        let target = d.project.viewState.loudnessTarget
        d.matchLoudnessToTarget()
        #expect(abs(d.project.masterGainDB - (target - r.integrated)) < 0.01)
        #expect(d.currentProjectLoudness == nil, "Out of date after an edit")
        d.measureWholeProjectLoudness()
        try await UIFixtures.waitForIdle(d)
        while d.panelState.isMeasuringLoudness { try await Task.sleep(for: .milliseconds(20)) }
        let again = try #require(d.currentProjectLoudness)
        #expect(LoudnessPanel.verdict(again.integrated, target: target).onTarget)
    }

    // MARK: Measurement panels

    /// P-41: the live analysis runs on any thread and finds a tone's pitch.
    @Test func analysisRunsOffTheMainThread() async {
        let rate = 48_000.0
        let tone = (0..<4096).map { Float(0.3 * sin(2 * .pi * 1000 * Double($0) / rate)) }
        let f = await Task.detached { AnalysisPanel.analyse([tone, tone], sampleRate: rate) }.value
        let peak = f.spectrum?.peakFrequency ?? 0
        #expect(abs(peak - 1000) < 30, "peak \(peak)")
        #expect((f.correlation ?? 0) > 0.99)
    }

    /// P-43: what a panel remembers lives on the document, not in the view.
    @Test func panelStateSurvivesSwitchingTabs() throws {
        let d = try UIFixtures.document()
        d.panelState.contrastForeground = TimeRange(0, 1)
        d.panelState.markerSearch = "intro"
        d.panels.show(.contrast)
        d.panels.show(.labels)
        d.panels.show(.contrast)
        #expect(d.panelState.contrastForeground == TimeRange(0, 1) && d.panelState.markerSearch == "intro")
    }

    /// P-44: the menu's Play at Speed variants honor the pitch setting like the panel.
    @Test func playAtSpeedMenusHonorThePitchSetting() throws {
        let src = try String(contentsOf: CommandRegistryTests.repo.appending(path: "Packages/SoniqueUI/Sources/SoniqueUI/Commands/Commands+Transport.swift"), encoding: .utf8)
        #expect(!src.contains("preservePitch: false"))
    }
}
