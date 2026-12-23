import Foundation
import SoniqueCore
import SwiftUI
import Testing
@testable import SoniqueUI

/// What the console says and does (UX rebuild §1.2, §1.8): the LCD's lines, the record target chip, the edit keys
/// and their reasons, the status line's priorities, banners.
@MainActor
struct ConsoleBehaviourTests {
    private func settings() -> AppSettings {
        AppSettings(defaults: UserDefaults(suiteName: "SoniqueConsole-\(UUID())") ?? .standard)
    }

    @Test func theSixEditKeysAreTheBriefsKeysWithRegistryNames() {
        let names = EditKeys.keys.map { $0.command.map { CommandRegistry.shared.command($0)?.shortTitle.uppercased() ?? "?" } ?? "EFFECTS…" }
        #expect(names == ["SPLIT", "DELETE", "TRIM", "FADE IN", "FADE OUT", "EFFECTS…"])
    }

    @Test func aKeyThatCantActGivesItsReasonFromTheRegistry() throws {
        let d = try UIFixtures.document()
        d.select { p, s in s.setCursor(0.5); s.trackIDs = [p.tracks[0].id] }
        let trim = try #require(CommandPresentation("edit.trim", document: d))
        #expect(!trim.isEnabled)
        #expect(trim.statusText == "Choose Range and select the part to keep")
        let split = try #require(CommandPresentation("edit.split", document: d))
        #expect(split.isEnabled, "With the playhead inside a clip, Split works")
    }

    @Test func theLCDSaysWhatIsSelected() throws {
        let d = try StopLosingWorkTests.twoTracks()
        d.clearAudioSelection()
        #expect(ConsoleLCD.selectionWords(d) == "No selection")
        d.timeline.timeFormat = .hhmmssMilliseconds
        d.select { p, s in s.setRange(1, 1.5); s.trackIDs = [p.tracks[0].id] }
        #expect(ConsoleLCD.selectionWords(d).hasPrefix("0:00.5 selected · "))
        d.select { p, s in s.clipIDs = [p.tracks[0].clips[0].id, p.tracks[1].clips[0].id] }
        #expect(ConsoleLCD.selectionWords(d) == "2 clips selected")
        var chapters = Track.labels(name: "Chapters")
        chapters.labels = [Label(start: 1, text: "Intro")]
        d.edit("Markers") { p, _ in p.tracks.append(chapters) }
        d.select { p, s in s.clipIDs = []; s.labelIDs = [p.tracks[2].labels[0].id] }
        #expect(ConsoleLCD.selectionWords(d) == "Marker “Intro”")
    }

    @Test func theLCDStateWordAndRecordTarget() throws {
        let d = try UIFixtures.document()
        d.transport = SimulatedTransport()
        #expect(ConsoleLCD.stateWord(d) == "STOPPED")
        d.recorder = SimulatedRecorder(blocks: d.store.blocks, project: { d.project })
        d.select { p, s in s.trackIDs = [p.tracks[0].id] }
        #expect(RecordTargetChip.text(d) == "Rec → Tone")
        d.select { _, s in s.trackIDs = [] }
        #expect(RecordTargetChip.text(d) == "Rec → New Track")
        (d.recorder as? SimulatedRecorder)?.unavailableReason = "No audio input device is connected. Connect a microphone or audio interface to record."
        #expect(RecordTargetChip.text(d) == "No Microphone")
        (d.recorder as? SimulatedRecorder)?.unavailableReason = "Sonique doesn't have permission to use the microphone."
        #expect(RecordTargetChip.text(d) == "Mic Access Off")
    }

    @Test func typingATimeParsesCommonForms() {
        #expect(MainTime.parse("1:23.4", format: .seconds, context: TimeContext()) == 83.4)
        #expect(MainTime.parse("83.4", format: .seconds, context: TimeContext()) == 83.4)
        #expect(MainTime.parse("1:02:03", format: .seconds, context: TimeContext()) == 3723)
        #expect(MainTime.parse("soon", format: .seconds, context: TimeContext()) == nil)
    }

    /// Priority (§1.8): the reason an action could not happen, then a done message, then the control under the
    /// pointer, then guidance for the state.
    @Test func theStatusLineShowsOneThingInPriorityOrder() throws {
        let d = try ScreenshotRenderer.demoDocument(settings: settings())
        d.clearAudioSelection()
        #expect(d.hints.current == nil)
        #expect(d.statusGuidance == "Drag clips to move them · Choose Range to select audio")
        d.hints.setHover("Mixer · ⌥⌘1", active: true)
        #expect(d.hints.current == "Mixer · ⌥⌘1")
        d.hints.show("Split at 0:31.2 · ⌘Z undoes")
        #expect(d.hints.current == "Split at 0:31.2 · ⌘Z undoes")
        d.hints.block("Drag across audio to select it first.")
        #expect(d.hints.current == "Drag across audio to select it first", "Sentence, no closing period")
        d.select { p, s in s.setRange(1, 2); s.trackIDs = [p.tracks[0].id] }
        #expect(d.statusGuidance == "Space plays from the playhead · Edit and Effects change the selection")
        let empty = try UIFixtures.document()
        empty.edit("Clear") { p, _ in p.tracks = [] }
        #expect(empty.statusGuidance == "Add audio or press Record to begin")
    }

    @Test func messagesGoToTheStatusLineAndErrorsToBanners() throws {
        let d = try UIFixtures.document()
        d.toast("Saved.", style: .success)
        #expect(d.hints.message == "Saved" && d.banners.isEmpty)
        d.toast("Select some audio first.", style: .warning)
        #expect(d.hints.blocked == "Select some audio first" && d.banners.isEmpty)
        d.present(CocoaError(.fileWriteOutOfSpace), doing: "Export")
        #expect(d.banners.count == 1)
        let b = try #require(d.banners.first)
        #expect(b.style == .error && b.message == "There isn't enough free disk space." && b.details != nil)
        #expect(b.lifetime == nil, "Errors stay until closed")
        #expect(Banner("x", style: .warning).lifetime == 8)
        d.closeBanner(b.id)
        #expect(d.banners.isEmpty)
    }

    @Test func keyCapsComeFromTheRegistry() {
        #expect(ConsoleShortcuts.cap("transport.playStop") == "SPACE")
        #expect(ConsoleShortcuts.cap("transport.record") == "R")
        #expect(ConsoleShortcuts.cap("edit.undo") == nil)
    }

    @Test func masterReadsInDecibels() {
        #expect(TransportZone.db(0) == "0 dB")
        #expect(TransportZone.db(-6) == "−6 dB")
        #expect(TransportZone.db(2.5) == "+2.5 dB")
    }
}
