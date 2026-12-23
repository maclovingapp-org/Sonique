import AppKit
import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueUI

/// Phase 8 of the UX rebuild: Home, Settings, Help, Quick Start and onboarding (A-04 to A-42).
@MainActor
@Suite(.serialized) struct HomeHelpSettingsTests {
    // MARK: Names in Help, the coach and onboarding exist in the interface

    /// Every string literal in the interface outside Help and onboarding, lower-cased, plus every command title.
    static var interfaceNames: Set<String> {
        let files = (CommandRegistryTests.swiftFiles("Packages/SoniqueUI/Sources/SoniqueUI") + CommandRegistryTests.swiftFiles("App/Sources"))
            .filter { !$0.path.contains("/Help/") && !$0.lastPathComponent.contains("Onboarding") }
        var names = Set<String>()
        let pattern = try? NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)""#)
        for f in files {
            guard let src = try? String(contentsOf: f, encoding: .utf8) else { continue }
            let ns = src as NSString
            pattern?.enumerateMatches(in: src, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
                if let m { names.insert(ns.substring(with: m.range(at: 1)).lowercased()) }
            }
        }
        for c in CommandRegistry.shared.ordered { names.insert(c.title.lowercased()); names.insert(c.title.replacingOccurrences(of: "…", with: "").lowercased()) }
        for p in PanelKind.allCases { names.insert(p.title.lowercased()) }
        for d in EffectRegistry.all { names.insert(d.name.lowercased()) }
        return names
    }

    static func exists(_ name: String, in names: Set<String>) -> Bool {
        let n = name.lowercased()
        return names.contains(n) || names.contains(n + "…") || names.contains(n.replacingOccurrences(of: "…", with: ""))
    }

    /// Help's How To, the Quick Start coach and onboarding name only controls that exist (§2 phase 8).
    @Test func everyControlNamedInHelpCoachAndOnboardingExists() throws {
        let names = Self.interfaceNames
        var missing: [String] = []
        for topic in HowTo.topics { for c in topic.controls where !Self.exists(c, in: names) { missing.append("How To › \(topic.title): \(c)") } }
        // The coach names the deck's keys and the Export key; the onboarding names Home's buttons.
        let coach = ["Split", "Fade Out", "Play", "Export", "Undo"]
        for c in coach where !Self.exists(c, in: names) { missing.append("coach: \(c)") }
        for (i, step) in QuickStartCoach.steps.enumerated() {
            let quoted = coach.filter { step.body.localizedCaseInsensitiveContains($0) }
            #expect(!quoted.isEmpty || i == 0, "step \(i + 1) names a control")
        }
        let onboardingSource = try String(contentsOf: CommandRegistryTests.repo.appending(path: "App/Sources/SoniqueOnboarding.swift"), encoding: .utf8)
        for c in ["Open File…", "New Recording", "Open the Demo Project"] {
            #expect(onboardingSource.contains(c), "onboarding says \(c)")
            if !Self.exists(c, in: names) { missing.append("onboarding: \(c)") }
        }
        #expect(!onboardingSource.contains("REC"), "the key is RECORD, and Home has New Recording (A-20)")
        #expect(missing.isEmpty, "\(missing)")
    }

    /// A-12: Help search reads the text, and How To answers everyday questions.
    @Test func helpSearchFindsTasksByTheirText() {
        #expect(HelpDocument.matching("noise").contains(.howTo))
        #expect(HelpDocument.matching("trim").contains(.howTo))
        #expect(HowTo.matching("background").map(\.id) == ["noise"])
        #expect(HelpDocument.allCases[1] == .howTo, "How To is the second document")
        let titles = HowTo.topics.map(\.title)
        for t in ["Remove a mistake", "Record a voice", "Add music under a voice", "Export an episode"] { #expect(titles.contains(t)) }
    }

    // MARK: Settings

    /// No preference key that nothing reads (§2 phase 8): every leaf key of `Preferences` is read somewhere
    /// outside the preferences file and the Settings panes.
    @Test func everyPreferenceKeyHasAReader() throws {
        func leaves(_ value: Any, prefix: String = "") -> [String] {
            let m = Mirror(reflecting: value)
            return m.children.flatMap { c -> [String] in
                guard let label = c.label else { return [] }
                let child = Mirror(reflecting: c.value)
                if prefix.isEmpty, child.displayStyle == .struct, !["spectrogram"].contains(label) {
                    return leaves(c.value, prefix: label + ".")
                }
                return [prefix + label]
            }
        }
        let keys = leaves(Preferences())
        #expect(keys.count > 40)
        let files = (CommandRegistryTests.swiftFiles("Packages/SoniqueUI/Sources/SoniqueUI") + CommandRegistryTests.swiftFiles("App/Sources"))
            .filter { !$0.path.contains("/Settings/") }
        // Preferences.swift counts only where it uses a key (applyNewTrackDefaults), not where it decodes one.
        let source = files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
            .components(separatedBy: "\n").filter { !$0.contains("decode") && !$0.contains("v(.") }.joined(separator: "\n")
        var unread: [String] = []
        for key in keys {
            let name = key.components(separatedBy: ".").last ?? key
            let re = try NSRegularExpression(pattern: "\\.\(NSRegularExpression.escapedPattern(for: name))\\b")
            if re.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) == nil { unread.append(key) }
        }
        #expect(unread.isEmpty, "keys nothing reads: \(unread)")
    }

    /// A-41: the sidebar search's keywords are the panes' row titles, word for word.
    @Test func settingsKeywordsAreRealRowTitles() throws {
        let source = CommandRegistryTests.swiftFiles("Packages/SoniqueUI/Sources/SoniqueUI/Settings")
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
            + (try String(contentsOf: CommandRegistryTests.repo.appending(path: "Packages/SoniqueUI/Sources/SoniqueUI/Audio/AudioSetupForm.swift"), encoding: .utf8))
        for pane in SettingsPane.allCases {
            for k in pane.keywords where !source.contains("\"\(k)\"") {
                Issue.record("\(pane.title): “\(k)” is not a row title")
            }
        }
        #expect(SettingsPane.allCases.map(\.title) == ["General", "Audio", "Recording", "Playback", "Editing", "Appearance",
                                                      "Export and Files", "Effects and Plug-ins", "Shortcuts", "Advanced"])
    }

    /// Settings saved before a key existed keep everything else (the new Space setting must not reset playback).
    @Test func olderSettingsKeepTheirValues() throws {
        let json = #"{"playback":{"cutPreviewBefore":4,"seekShort":2,"soloMode":"Exclusive"},"recording":{"overdub":false}}"#
        let p = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
        #expect(p.playback.cutPreviewBefore == 4 && p.playback.seekShort == 2 && p.playback.soloMode == .exclusive)
        #expect(!p.playback.spacePlaysSelection)
    }

    /// Settings › Playback › "Space plays only the selection when there is one".
    @Test func spaceCanPlayOnlyTheSelection() throws {
        let (d, transport) = try InteractionModelTests.document()
        d.select { _, s in s.setRange(1, 1.5) }
        d.setPlayhead(0.2)
        d.togglePlayPause()
        #expect(transport.lastPlay?.start == 0.2 && transport.lastPlay?.end == nil, "off: Space plays from the playhead")
        d.stop()
        d.settings.prefs.playback.spacePlaysSelection = true
        d.togglePlayPause()
        #expect(transport.lastPlay?.start == 1 && transport.lastPlay?.end == 1.5)
        d.stop()
    }

    /// A-10: the New audio tracks settings apply to imported tracks too.
    @Test func newTrackDefaultsApplyToImports() async throws {
        let src = try UIFixtures.document()
        let url = FileManager.default.temporaryDirectory.appending(path: "sonique-defaults-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try ExportRunner.run(ExportJob(project: src.project, store: src.store.blocks, range: nil, trackIDs: nil, settings: .defaults(for: .wav),
                                       includeMasterEffects: false, normalize: false, trimSilence: false, metadata: ProjectMetadata(), chapters: [], url: url)) { _ in }
        let d = try UIFixtures.document()
        d.settings.prefs.tracks.defaultView = .spectrogram
        await d.importFiles([url], at: 5, intoSelectedTrack: false)?.value
        #expect(d.project.audioTracks.last?.view.mode == .spectrogram)
    }

    // MARK: Home, Help and Quick Start details

    @Test func pathsShowTheRealHomeAsTilde() {
        #expect(PathDisplay.abbreviate("/Users/sam/Music/Show", home: "/Users/sam") == "~/Music/Show")
        #expect(PathDisplay.abbreviate("/Users/samuel/x", home: "/Users/sam") == "/Users/samuel/x")
        #expect(PathDisplay.abbreviate("/Volumes/Disk/a", home: "/Users/sam") == "/Volumes/Disk/a")
    }

    @Test func releaseNotesSkipUnreleasedVersionsAndFormatDates() {
        let notes = ReleaseNotes.parse("""
        ## 1.2.0 — 2026-11-20
        - New look
        ## 1.1.0 — 2026-11-16 (not released: the build failed)
        - Old
        ## 1.0.1 — 2026-11-14
        - Fix
        """)
        #expect(notes.map(\.version) == ["1.2.0", "1.0.1"])
        #expect(notes[0].date?.contains("2026") == true && notes[0].date?.contains("November") == true)
    }

    @Test func homeOpensAudacityProjectsAndTemplatesSpeakPlainly() {
        #expect(HomeView.canOpen(URL(fileURLWithPath: "/tmp/a.aup3")))
        #expect(!HomeView.canOpen(URL(fileURLWithPath: "/tmp/a.pdf")))
        let music = ProjectTemplate.musicStereo48k.makeProject(settings: Preferences())
        #expect(music.viewState.snap == .off && music.viewState.timeFormat == .beatsAndBars, "A-24")
        #expect(ProjectTemplate.podcastStereo.makeProject(settings: Preferences()).tracks.contains { $0.name == "Music" })
    }

    /// A-23: a step counts only what happens after it appears; the last step finishes when Export opens.
    @Test func quickStartStepsCountOnlyNewWork() {
        let split = CommandRegistry.title("edit.split")
        #expect(!QuickStartCoach.stepIsDone(1, selectionIsCursor: false, lastEdit: split, editedSinceShown: false, isPlaying: false, exportOpen: false),
                "after Back, the old Split doesn't skip the step again")
        #expect(QuickStartCoach.stepIsDone(1, selectionIsCursor: false, lastEdit: split, editedSinceShown: true, isPlaying: false, exportOpen: false))
        #expect(QuickStartCoach.stepIsDone(4, selectionIsCursor: true, lastEdit: "", editedSinceShown: false, isPlaying: false, exportOpen: true))
        #expect(!QuickStartCoach.steps.contains { $0.body.contains("wheel") || $0.body.contains("Selection display") }, "the coach speaks of the rebuilt console")
    }

    @Test func diagnosticsListTheAudioDevices() {
        let text = Diagnostics.reportText()
        #expect(text.contains("# Audio devices"))
        #expect(!text.contains(" — "))
    }
}
