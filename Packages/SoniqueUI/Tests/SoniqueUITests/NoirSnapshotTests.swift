import AppKit
import SoniqueCore
import SoniqueDSP
import SwiftUI
import Testing
@testable import SoniqueUI

/// Offscreen PNGs of every Console Noir screen for design review. Runs only with NOIR_SNAPSHOT_DIR set
/// (NOIR_SNAPSHOT_DIR=/tmp/noir swift test --filter NoirSnapshot). Windows sit far outside every display,
/// the process never activates, nothing takes focus, and the microphone is never opened.
@MainActor
@Suite(.serialized) struct NoirSnapshotTests {
    nonisolated static var dir: URL? {
        ProcessInfo.processInfo.environment["NOIR_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private func settings() -> AppSettings {
        AppSettings(defaults: UserDefaults(suiteName: "SoniqueNoir-\(UUID())") ?? .standard)
    }

    private func write(_ rep: NSBitmapImageRep?, _ name: String) throws {
        let dir = try #require(Self.dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try ScreenshotRenderer.write(try #require(rep), to: dir.appendingPathComponent("\(name).png"))
    }

    private func shot<V: View>(_ name: String, _ view: V, size: CGSize) async throws {
        let window = ScreenshotRenderer.makeWindow(size: size, appearance: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        ScreenshotRenderer.settle(window, seconds: 0.5)
        try await Task.sleep(for: .milliseconds(400))
        ScreenshotRenderer.settle(window, seconds: 0.2)
        try write(ScreenshotRenderer.capture(window), name)
        window.orderOut(nil)
    }

    @Test(.enabled(if: dir != nil)) func controlGallery() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try await shot("gallery-controls", ControlGallery(), size: CGSize(width: 1100, height: 900))
        try await shot("gallery-sheet", GallerySheet().environment(\.noirSheetMaxHeight, 560), size: CGSize(width: 560, height: 560))
        NoirTheme.shared.increaseContrast = true
        try await shot("gallery-controls-contrast", ControlGallery(), size: CGSize(width: 1100, height: 900))
        NoirTheme.shared.increaseContrast = false
    }

    static let editorSizes: [CGSize] = [CGSize(width: 880, height: 600), CGSize(width: 1040, height: 680), CGSize(width: 1200, height: 760),
                                        CGSize(width: 1440, height: 900), CGSize(width: 1728, height: 1117), CGSize(width: 2560, height: 1440)]

    static func sizeName(_ s: CGSize) -> String { String(format: "%04dx%04d", Int(s.width), Int(s.height)) }

    @Test(.enabled(if: dir != nil)) func editorScreens() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        for size in Self.editorSizes {
            let doc = try ScreenshotRenderer.demoDocument(settings: settings())
            doc.fitToWidth()
            doc.select { _, s in s.setRange(31.2, 38.6) }
            try write(await ScreenshotRenderer.projectWindow(model: doc, size: size, appearance: .darkAqua), "editor-\(Self.sizeName(size))")
        }
    }

    /// Which editor states to render (NOIR_SNAPSHOT_STATES=all for every one; default: the main ones).
    nonisolated static var allStates: Bool { ProcessInfo.processInfo.environment["NOIR_SNAPSHOT_STATES"] == "all" }

    private func demo(_ configure: (DocumentModel) -> Void = { _ in }) throws -> DocumentModel {
        let d = try ScreenshotRenderer.demoDocument(settings: settings())
        configure(d)
        d.fitToWidth()
        return d
    }

    @Test(.enabled(if: dir != nil)) func editorStates() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        for size in [ConsoleMetrics.defaultWindow, ConsoleMetrics.minimumWindow] {
            let n = Self.sizeName(size)
            func shot(_ name: String, _ d: DocumentModel) async throws {
                try write(await ScreenshotRenderer.projectWindow(model: d, size: size, appearance: .darkAqua), "state-\(name)-\(n)")
            }
            try await shot("selection", try demo { d in d.select { p, s in s.setRange(31.2, 38.6); s.trackIDs = Set(p.audioTracks.prefix(1).map(\.id)) } })
            try await shot("loop", try demo { d in d.edit("Snapshot") { p, _ in p.isLooping = true; p.loopRegion = TimeRange(20, 55) } })
            try await shot("metronome", try demo { $0.settings.prefs.recording.metronome = true })
            try await shot("recording", try demo { $0.debugForceRecordingLook = true })
            let blocks = try BlockStore.temporary()
            let empty = DocumentModel(store: ProjectStore(project: Project(sampleRate: 48_000, tracks: []), blocks: blocks), settings: settings(), startEngine: false)
            empty.displayName = "Untitled"
            try await shot("empty", empty)
            try await shot("many-tracks", try demo { d in
                for i in 0..<9 { d.addTrack(.audio, channels: i % 2 + 1) }
                d.edit("Snapshot") { p, _ in
                    p.tracks[3].name = "A very long track name that will not fit the header column at all"
                    p.tracks[4].isCollapsed = true
                    p.tracks[5].height = 70
                    p.tracks[6].isArmed = true; p.tracks[6].isMuted = true; p.tracks[6].isSoloed = true
                    p.viewState.autoTrackHeights = false
                }
            })
            try await shot("side-and-bottom", try demo { $0.panels.show(.effectsRack); $0.panels.show(.mixer) })
            if Self.allStates {
                for p in PanelKind.allCases {
                    try await shot("panel-\(p.rawValue)", try demo { $0.panels.show(p); $0.select { _, s in s.setRange(31.2, 38.6) } })
                }
                for f in TimeFormat.allCases {
                    try await shot("format-\(String(describing: f))", try demo { d in d.timeline.timeFormat = f; d.select { _, s in s.setRange(3731.2, 3738.6) } })
                }
            }
        }
        // Increase Contrast at the default size.
        NoirTheme.shared.increaseContrast = true
        defer { NoirTheme.shared.increaseContrast = false }
        try write(await ScreenshotRenderer.projectWindow(model: try demo { $0.select { _, s in s.setRange(31.2, 38.6) } },
                                                         size: ConsoleMetrics.defaultWindow, appearance: .darkAqua), "state-contrast-1200x0760")
    }

    /// Phase 6 review: the everyday panels with real content at 880×600 and 1200×760, every side panel open
    /// at once (the named switcher, P-05), and a narrow 280 pt side dock.
    @Test(.enabled(if: dir != nil)) func panelScreens() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        for size in [ConsoleMetrics.minimumWindow, ConsoleMetrics.defaultWindow] {
            let n = Self.sizeName(size)
            func shot(_ name: String, _ d: DocumentModel) async throws {
                try write(await ScreenshotRenderer.projectWindow(model: d, size: size, appearance: .darkAqua), "panel6-\(name)-\(n)")
            }
            try await shot("mixer", try demo { $0.panels.show(.mixer) })
            try await shot("effects", try demo { d in
                let first = d.project.audioTracks[0].id
                d.select { _, s in s.trackIDs = [first] }
                for fx in EffectRegistry.realtimeEffects.prefix(2) { d.addRackEffect(fx.id, parameters: fx.defaultParameters, target: .track(first)) }
                d.panels.show(.effectsRack)
            })
            try await shot("inspector-clip", try demo { d in
                let t = d.project.audioTracks[0]
                d.select { _, s in s.setRange(t.clips[0].start + 1, t.clips[0].start + 3); s.trackIDs = [t.id] }
                d.panels.show(.inspector)
            })
            try await shot("inspector-project", try demo { d in d.selectNone(); d.select { _, s in s.trackIDs = [] }; d.panels.show(.inspector) })
            try await shot("markers", try demo { d in
                d.panels.show(.labels)
                if let l = d.project.tracks.first(where: { $0.kind == .label })?.labels.first { d.goToMarker(l.id) }
            })
            try await shot("history", try demo { d in
                d.edit("Change Volume") { p, _ in p.tracks[0].gainDB = -3 }
                d.edit("Split") { _, _ in }
                d.panels.show(.history)
            })
            try await shot("loudness", try demo { d in
                d.panelState.projectLoudness = ProjectLoudness(integrated: -18.3, range: 6.2, truePeak: -0.4, projectHash: d.project.hashValue)
                d.panels.show(.loudness)
            })
            try await shot("all-side", try demo { d in
                for p in [PanelKind.effectsRack, .labels, .loudness, .history, .inspector] { d.panels.show(p) }
            })
            try await shot("side-and-bottom", try demo { $0.panels.show(.inspector); $0.panels.show(.mixer) })
        }
        let narrow = try demo { d in
            d.panels.trailingWidth = 280
            for p in [PanelKind.effectsRack, .labels, .loudness, .history, .inspector] { d.panels.show(p) }
        }
        try write(await ScreenshotRenderer.projectWindow(model: narrow, size: CGSize(width: 1040, height: 760), appearance: .darkAqua), "panel6-narrow-side-1040x0760")
    }

    /// AFTER.md's before/after pairs: the same states as `Docs/ux-rebuild/screens`, plus the Quick Start coach
    /// beside an open side panel (P-57).
    @Test(.enabled(if: dir != nil)) func afterImages() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        for size in [ConsoleMetrics.minimumWindow, ConsoleMetrics.defaultWindow] {
            let n = Self.sizeName(size)
            try write(await ScreenshotRenderer.projectWindow(model: try demo { $0.select { _, s in s.setRange(31.2, 38.6) } }, size: size, appearance: .darkAqua), "after-editor-\(n)")
            try write(await ScreenshotRenderer.projectWindow(model: try demo { $0.select { _, s in s.setRange(31.2, 38.6) } }, size: size, appearance: .darkAqua, expandedConsole: true), "after-expanded-\(n)")
            try write(await ScreenshotRenderer.projectWindow(model: try demo { $0.panels.show(.mixer) }, size: size, appearance: .darkAqua), "after-state-panel-mixer-\(n)")
            try write(await ScreenshotRenderer.projectWindow(model: try demo { $0.panels.show(.inspector); $0.quickStartStep = 1 }, size: size, appearance: .darkAqua), "after-coach-side-panel-\(n)")
        }
        let blocks = try BlockStore.temporary()
        let empty = DocumentModel(store: ProjectStore(project: Project(sampleRate: 48_000, tracks: []), blocks: blocks), settings: settings(), startEngine: false)
        empty.displayName = "Untitled"
        try write(await ScreenshotRenderer.projectWindow(model: empty, size: ConsoleMetrics.defaultWindow, appearance: .darkAqua), "after-state-empty-1200x0760")
        try write(await ScreenshotRenderer.projectWindow(model: try demo { d in for _ in 0..<9 { d.addTrack(.audio, channels: 1) } }, size: ConsoleMetrics.minimumWindow, appearance: .darkAqua), "after-state-many-tracks-0880x0600")
        try write(await ScreenshotRenderer.projectWindow(model: try demo { $0.panels.show(.inspector); $0.select { _, s in s.setRange(31.2, 38.6) } }, size: ConsoleMetrics.defaultWindow, appearance: .darkAqua), "after-state-panel-inspector-1200x0760")
        try await shot("after-screen-home-1040x0680", HomeView(), size: CGSize(width: 1040, height: 680))
        let nav = SettingsNavigation()
        nav.selection = .editing
        try await shot("after-screen-settings-editing-860", SettingsView(navigation: nav), size: CGSize(width: 860, height: 640))
    }

    /// The console alone at the minimum and default widths (the deck's two key layouts).
    @Test(.enabled(if: dir != nil)) func consoleAlone() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let doc = try ScreenshotRenderer.demoDocument(settings: settings())
        doc.fitToWidth()
        doc.select { p, s in s.setRange(12, 19.4); s.trackIDs = [p.tracks[0].id] }
        for width in [880.0, 1200.0, 1728.0] {
            let m = ConsoleMetrics(windowSize: CGSize(width: width, height: 760))
            let size = CGSize(width: m.contentWidth + 24, height: m.contentHeight + 20)
            let window = ScreenshotRenderer.makeWindow(size: size, appearance: .darkAqua, style: [.borderless])
            window.contentView = NSHostingView(rootView: ConsoleView(model: doc, m: m).padding(.horizontal, 12).padding(.vertical, 10)
                .frame(width: size.width, height: size.height).background(Noir.body).noirScreen())
            ScreenshotRenderer.settle(window, seconds: 0.4)
            let image = try #require(ScreenshotRenderer.capture(window))
            window.orderOut(nil)
            try write(image, "console-\(Int(width))")
        }
    }

    /// Every sheet at its own size (the content's height, at most the default window's limit).
    @Test(.enabled(if: dir != nil)) func sheets() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let doc = try ScreenshotRenderer.demoDocument(settings: settings())
        doc.select { _, s in s.setRange(31.2, 38.6) }
        var all: [(String, AnyView)] = LayoutFitTests.allSheets().map { ($0.0, AnyView(ScreenshotRenderer.sheet($0.1, model: doc))) }
        all.append(("addMacroStep", AnyView(AddMacroStepSheet { _ in })))
        if let comp = EffectRegistry.descriptor(id: "sonique.compressor") {
            all.append(("effect-rackEdit", AnyView(EffectSheetView(model: doc, descriptor: comp, mode: .editRack))))
            let none = try ScreenshotRenderer.demoDocument(settings: settings())
            none.select { _, s in s.setCursor(0); s.trackIDs = [] }
            all.append(("effect-nothingSelected", AnyView(EffectSheetView(model: none, descriptor: comp, mode: .apply))))
        }
        let setup = try ScreenshotRenderer.demoDocument(settings: settings())
        setup.audioSetupOffersRecord = true
        all.append(("audioSetup-newRecording", AnyView(AudioSetupPopover(model: setup))))
        for (name, view) in all {
            let v = view.environment(\.noirSheetMaxHeight, ConsoleMetrics.defaultWindow.height - 120).noirScreen()
            let size = NSHostingController(rootView: v).sizeThatFits(in: CGSize(width: 900, height: 2000))
            try await shot("sheet-\(name)", v.background(Noir.body), size: CGSize(width: ceil(size.width), height: ceil(size.height)))
        }
    }
}

/// Every Noir control in its states, on the body, in a tray and on a card.
@MainActor
struct ControlGallery: View {
    @State private var on = true
    @State private var off = false
    @State private var slider = 0.4
    @State private var number = 12.0
    @State private var popup = "Built-in Microphone"
    @State private var seg = 1
    @State private var text = "Interview"
    @State private var search = ""
    @State private var expanded = true
    @State private var knob = -3.0
    @State private var sel: Int? = 2

    struct Item: Identifiable { let id: Int; let name: String }

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Keys on the body").noirCaption()
                HStack(spacing: 10) {
                    Button("Cancel") {}.buttonStyle(.noir)
                    Button("Export") {}.buttonStyle(.noirProminent)
                    Button("Small") {}.buttonStyle(.noirCompact)
                    Button("Off") {}.buttonStyle(.noir).disabled(true)
                }
                HStack(spacing: 10) {
                    Button("Apply") {}.buttonStyle(.noirPrimary)
                    Button("Cancel") {}.buttonStyle(.noirLarge)
                    Button { } label: { Image(systemName: "magnifyingglass") }.buttonStyle(NoirIconKeyStyle()).accessibilityLabel("Search")
                    Button { } label: { Image(systemName: "dot.squareshape.split.2x2") }.buttonStyle(NoirIconKeyStyle(isOn: true)).accessibilityLabel("Snap")
                    Button { } label: { Image(systemName: "slider.vertical.3") }.buttonStyle(NoirIconKeyStyle(size: 36)).accessibilityLabel("Mixer")
                }
                Text("Trays").noirCaption()
                NoirKeyTray {
                    Button { } label: { Image(systemName: "arrow.uturn.backward") }.buttonStyle(NoirTrayKeyStyle(width: 30)).accessibilityLabel("Undo")
                    Button { } label: { Image(systemName: "arrow.uturn.forward") }.buttonStyle(NoirTrayKeyStyle(width: 30)).disabled(true).accessibilityLabel("Redo")
                }
                NoirKeyTray {
                    ForEach(["cursorarrow", "scissors", "magnifyingglass", "arrow.left.and.right.square", "pencil.tip"], id: \.self) { g in
                        Button { } label: { Image(systemName: g) }.buttonStyle(NoirTrayKeyStyle(width: 34, isOn: g == "cursorarrow")).accessibilityLabel(g)
                    }
                }
                HStack(spacing: 6) {
                    Button("Split") {}.buttonStyle(NoirKeyStyle(size: .regular, expands: true))
                    Button("Effect") {}.buttonStyle(NoirKeyStyle(size: .regular, expands: true))
                }
                .padding(3).frame(width: 360).noirKeyTrayBackground()
                NoirKeyTray {
                    NoirTrackKey(.mute, label: "Mute", isOn: $on)
                    NoirTrackKey(.solo, label: "Solo", isOn: $on)
                    NoirTrackKey(.arm, label: "Arm", isOn: $on)
                    NoirTrackKey(.monitor, label: "Monitor", isOn: $on)
                }
                NoirKeyTray {
                    NoirTrackKey(.mute, label: "Mute", isOn: $off)
                    NoirTrackKey(.solo, label: "Solo", isOn: $off)
                    NoirTrackKey(.arm, label: "Arm", isOn: $off)
                    NoirTrackKey(.monitor, label: "Monitor", isOn: $off)
                }
                NoirSegmented("Format", selection: $seg) { Text("WAV").tag(0); Text("MP3").tag(1); Text("FLAC").tag(2) }
                HStack(spacing: 8) {
                    NoirKeyHint("U"); NoirKeyHint("M", filled: true); NoirKeyHint("SPACE")
                }
                Text("Knobs and meters").noirCaption()
                HStack(spacing: 20) {
                    NoirKnob("Gain", value: $knob, in: -60...12, format: { String(format: "%+.1f dB", $0) })
                    NoirKnob("Pan", value: $slider, in: -1...1, inline: false)
                    NoirLevelBar(level: 0.8).frame(width: 5, height: 112)
                    NoirLevelBar(level: 0.98).frame(width: 5, height: 112)
                }
                Text("Transport and display").noirCaption()
                HStack(spacing: 18) {
                    NoirLCD {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Circle().fill(Noir.record).frame(width: 12, height: 12); Text("Recording").font(Noir.label(13)) }
                            Text("250705_01.WAV").font(Noir.label(13))
                            Spacer()
                            Text("0.09.07").font(Noir.label(38))
                        }
                    }
                    .frame(width: 228, height: 139)
                    VStack(spacing: 10) {
                        NoirKeyTray {
                            Button { } label: { StopGlyph(size: 12) }.buttonStyle(NoirTransportKeyStyle()).accessibilityLabel("Stop")
                            Button { } label: { PlayPauseGlyph(playing: true, size: 15) }.buttonStyle(NoirTransportKeyStyle(.play, isActive: true)).accessibilityLabel("Play")
                            Button { } label: { RecordGlyph(size: 14, active: false) }.buttonStyle(NoirTransportKeyStyle(.record)).accessibilityLabel("Record")
                            Button { } label: { Image(systemName: "repeat") }.buttonStyle(NoirTransportKeyStyle(.loop, isActive: true)).accessibilityLabel("Loop")
                        }
                        VolumeSlider(value: $knob, label: "Volume", read: { MeterLevels(peak: [0.5, 0.7], rms: [0.2, 0.3], hold: [0.8, 0.9], clipped: false) }).frame(width: 160, height: 24)
                    }
                }
            }
            .frame(width: 560, alignment: .leading)
            VStack(alignment: .leading, spacing: 16) {
                NoirSection("Switches") {
                    Toggle("Show Home when Sonique opens", isOn: $on)
                    Toggle("Check for updates automatically", isOn: $off)
                    NoirCheckbox("Match case", isOn: $on)
                    NoirCheckbox("Whole words", isOn: $off)
                }
                NoirSection("Values", footer: "Pop-ups truncate in the middle at their maximum width.") {
                    NoirPicker("Input", selection: $popup) {
                        Text("Built-in Microphone").tag("Built-in Microphone")
                        Text("A very long audio interface name that will not fit at all").tag("long")
                    }
                    NoirRow("Buffer", detail: "Smaller is faster, larger is safer.") { NoirNumberField("Buffer", value: $number, in: 1...100, unit: "ms") }
                    NoirRow("Level") { NoirSlider("Level", value: $slider, in: 0...1, valueText: { String(format: "%.0f%%", $0 * 100) }).frame(width: 180) }
                    NoirRow("Name") { TextField("Name", text: $text).frame(width: 180) }
                }
                NoirSearchField("Search settings", text: $search)
                NoirDisclosure("Advanced", isExpanded: $expanded) {
                    Text("Shown when open.").foregroundStyle(Noir.ink2)
                }
                NoirList([Item(id: 1, name: "Interview, Episode 12"), Item(id: 2, name: "Music Bed"), Item(id: 3, name: "Chapters")], selection: $sel) { item in
                    Text(item.name)
                }
                .frame(height: 140)
                .noirTray()
            }
            .frame(width: 440)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Noir.body)
        .noirScreen()
    }
}

/// The sheet scaffold with sections.
@MainActor
struct GallerySheet: View {
    @State private var on = true
    @State private var fmt = "WAV"
    var body: some View {
        NoirSheet("Export Audio", systemImage: "square.and.arrow.up", caption: "1:42", primaryTitle: "Export", primary: {}, secondary: {
            Button("Edit Metadata") {}.buttonStyle(.noir)
        }) {
            NoirSection("Format") {
                NoirPicker("Format", selection: $fmt) { Text("WAV").tag("WAV"); Text("MP3").tag("MP3") }
                Toggle("Include labels as chapters", isOn: $on)
            }
            NoirSection("Location") {
                NoirRow("Folder") { Text("~/Music").foregroundStyle(Noir.ink2) }
            }
        }
    }
}
