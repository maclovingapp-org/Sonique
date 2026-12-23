import AppKit
import SoniqueCore
import SwiftUI
import Testing
@testable import SoniqueUI

/// Nothing is larger than the window (BUILD_PROMPT §13.2): every part of the editor, given the space
/// `ConsoleMetrics` allots it, asks for no more than that, at the minimum size and the other targets,
/// with no panel, each panel alone, and a side plus a bottom panel. Offscreen; nothing is shown.
@MainActor
@Suite(.serialized) struct LayoutFitTests {
    static let sizes: [CGSize] = [ConsoleMetrics.minimumWindow, CGSize(width: 1040, height: 680), ConsoleMetrics.defaultWindow,
                                  CGSize(width: 1440, height: 900), CGSize(width: 2560, height: 1440)]

    private func settings() -> AppSettings {
        AppSettings(defaults: UserDefaults(suiteName: "SoniqueFit-\(UUID())") ?? .standard)
    }

    /// The size `view` takes when offered `size` (it must not be larger).
    static func measured<V: View>(_ view: V, in size: CGSize) -> CGSize {
        let host = NSHostingController(rootView: view.noirScreen())
        return host.sizeThatFits(in: size)
    }

    static func expectFits<V: View>(_ view: V, in size: CGSize, _ what: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let got = measured(view, in: size)
        #expect(got.width <= size.width + 0.5 && got.height <= size.height + 0.5,
                "\(what) wants \(got) in \(size)", sourceLocation: sourceLocation)
    }

    private func check(_ doc: DocumentModel, at size: CGSize, _ label: String) {
        let m = ConsoleMetrics(windowSize: size)
        Self.expectFits(TitleBar(model: doc, compact: m.widthClass == .xs), in: CGSize(width: size.width, height: ConsoleMetrics.titleBarHeight), "title bar (\(label))")
        Self.expectFits(WorkflowBar(model: doc), in: CGSize(width: size.width, height: ConsoleMetrics.workflowBarHeight), "workflow bar (\(label))")
        Self.expectFits(WorkspaceView(model: doc, m: m), in: CGSize(width: size.width, height: m.workspaceHeight), "workspace (\(label))")
        Self.expectFits(ConsoleView(model: doc, m: m), in: CGSize(width: m.contentWidth, height: m.contentHeight), "console (\(label))")
        #expect(m.workspaceHeight >= ConsoleMetrics.minimumTimelineHeight, "workspace \(m.workspaceHeight) at \(size)")
    }

    /// The measure reports overflow: a fixed-size view wider than what it is offered.
    @Test func measuringCatchesOverflow() {
        let wide = Self.measured(Text(String(repeating: "W", count: 200)).fixedSize(), in: CGSize(width: 100, height: 100))
        #expect(wide.width > 100)
        let flexible = Self.measured(Color.clear, in: CGSize(width: 100, height: 100))
        #expect(flexible == CGSize(width: 100, height: 100))
        // The old window's 980×760 minimum frame would have failed at 880×600.
        let old = Self.measured(Color.clear.frame(minWidth: 980, minHeight: 760), in: ConsoleMetrics.minimumWindow)
        #expect(old.width > 880)
    }

    @Test func editorFitsWithoutPanels() throws {
        for size in Self.sizes {
            let doc = try ScreenshotRenderer.demoDocument(settings: settings())
            check(doc, at: size, "no panel at \(size)")
        }
    }

    @Test func editorFitsWithEachPanel() throws {
        for size in [ConsoleMetrics.minimumWindow, ConsoleMetrics.defaultWindow] {
            for p in PanelKind.allCases {
                let doc = try ScreenshotRenderer.demoDocument(settings: settings())
                doc.panels.show(p)
                check(doc, at: size, "\(p.rawValue) at \(size)")
            }
            let both = try ScreenshotRenderer.demoDocument(settings: settings())
            both.panels.show(.effectsRack)
            both.panels.show(.mixer)
            check(both, at: size, "side and bottom at \(size)")
        }
    }

    /// P-01: at every supported window size, and every height the bottom dock or drawer can have there, the
    /// Mixer's strip (and the master strip) needs no more height than the dock gives it, so no strip ever
    /// scrolls vertically.
    @Test func mixerStripNeverExceedsItsDock() throws {
        let doc = try ScreenshotRenderer.demoDocument(settings: settings())
        let track = try #require(doc.project.audioTracks.first)
        let sizes = Self.sizes + [CGSize(width: 1040, height: 700), CGSize(width: 1728, height: 1117), CGSize(width: 1200, height: 640)]
        for size in sizes {
            let m = ConsoleMetrics(windowSize: size)
            let header = PanelHeader.height + 1
            var heights: [CGFloat]
            if m.bottomPanelsAsDrawer {
                heights = [m.bottomDrawerHeight]
            } else {
                let lo = ConsoleMetrics.bottomDockMinHeight, hi = max(m.bottomDockMaxHeight, lo)
                heights = [lo, min(max(240, lo), hi), hi]
            }
            for dock in heights {
                let content = dock - header
                let layout = StripLayout(contentHeight: content)
                let stripH = content
                #expect(layout.boardHeight <= content + 0.5, "\(layout) strip needs \(layout.boardHeight) in \(content) at \(size)")
                let offered = CGSize(width: StripLayout.width, height: stripH)
                Self.expectFits(ChannelStrip(model: doc, track: track, layout: layout).frame(height: stripH), in: offered, "channel strip at \(size), dock \(dock)")
                Self.expectFits(MasterStrip(model: doc, layout: layout).frame(height: stripH), in: offered, "master strip at \(size), dock \(dock)")
                let measuredStrip = Self.measured(ChannelStrip(model: doc, track: track, layout: layout).fixedSize(horizontal: false, vertical: true), in: offered)
                #expect(measuredStrip.height <= stripH + 0.5, "strip's own height \(measuredStrip.height) > \(stripH) at \(size)")
            }
        }
        // At the default window and default dock height the full strip (vertical fader) fits.
        let m = ConsoleMetrics(windowSize: ConsoleMetrics.defaultWindow)
        #expect(StripLayout(contentHeight: min(240, m.bottomDockMaxHeight) - PanelHeader.height - 1) == .full)
    }

    @Test func emptyProjectAndManyTracksFit() throws {
        let blocks = try BlockStore.temporary()
        let empty = DocumentModel(store: ProjectStore(project: Project(sampleRate: 48_000, tracks: []), blocks: blocks), settings: settings(), startEngine: false)
        check(empty, at: ConsoleMetrics.minimumWindow, "empty project")
        let many = try ScreenshotRenderer.demoDocument(settings: settings())
        for i in 0..<9 { many.addTrack(.audio, channels: i % 2 + 1) }
        many.edit("Long name") { p, _ in p.tracks[3].name = "A very long track name that will not fit the header column at all" }
        check(many, at: ConsoleMetrics.minimumWindow, "12 tracks")
    }

    @Test func autoTrackHeightsFillTheTray() throws {
        let doc = try ScreenshotRenderer.demoDocument(settings: settings())
        let heights = TrackLayout.heights(for: doc.project, fill: 600)
        // Audio tracks grow (never past 220) and the label track keeps its height.
        #expect(heights[0] > 104 && heights[0] <= 220)
        #expect(heights[1] > 132 && heights[1] <= 220)
        #expect(heights[2] == 64)
        #expect(heights.reduce(0, +) <= 600 - TrackLayout.addRowHeight + 1)
        // When there is no room, tracks keep their defaults and the stack scrolls.
        #expect(TrackLayout.heights(for: doc.project, fill: 200) == [104, 132, 64])
        // After a manual resize the stored heights win.
        doc.timeline.laneHeights = Dictionary(uniqueKeysWithValues: zip(doc.project.tracks.map(\.id), heights.map(Double.init)))
        doc.freezeAutoTrackHeights()
        #expect(!doc.project.viewState.autoTrackHeights)
        #expect(TrackLayout(project: doc.project, fill: 900).lanes.map(\.height) == heights)
    }

    /// Every sheet in the app, with what it needs to show.
    static func allSheets() -> [(String, DocumentSheet)] {
        [("effect-compressor", .effect(id: "sonique.compressor", mode: .apply)),
         ("effect-graphicEQ", .effect(id: "sonique.graphicEQ", mode: .apply)),
         ("effect-filterCurve", .effect(id: "sonique.filterCurveEQ", mode: .apply)),
         ("effect-noiseReduction", .effect(id: "sonique.noiseReduction", mode: .apply)),
         ("effect-tone", .effect(id: "sonique.tone", mode: .apply)),
         ("effect-rack", .effect(id: "sonique.compressor", mode: .addToRack)),
         ("export", .export(.project)), ("share", .share), ("export-selection", .export(.selection)), ("export-tracks", .export(.tracks)),
         ("exportMultiple", .exportMultiple), ("metadata", .metadata), ("labelEditor", .labelEditor),
         ("splitAtSilences", .splitAtSilences(detach: false)), ("timerRecord", .timerRecord), ("latency", .latency),
         ("resample", .resample), ("rawImport", .rawImport(URL(fileURLWithPath: "/tmp/sonique-raw-sample.raw"))),
         ("projectRate", .projectRate), ("tempo", .tempo),
         ("analysisReport", .analysisReport(id: UUID())), ("transcribe", .transcribe), ("audioUnit", .audioUnit(effectInstanceID: UUID()))]
    }

    @Test func everySheetFitsTheMinimumWindow() throws {
        let doc = try ScreenshotRenderer.demoDocument(settings: settings())
        doc.select { _, s in s.setRange(31.2, 38.6) }
        let window = ConsoleMetrics.minimumWindow
        for (name, sheet) in Self.allSheets() {
            Self.expectFits(DocumentSheetHost(model: doc, sheet: sheet).environment(\.noirSheetMaxHeight, window.height - 120),
                            in: window, "sheet \(name)")
        }
        Self.expectFits(AddMacroStepSheet { _ in }.environment(\.noirSheetMaxHeight, window.height - 120), in: window, "sheet addMacroStep")
    }

    /// No deck label truncates at 880 pt (§1.2): every edit key's name fits its key, and the transport captions
    /// fit under their controls.
    @Test func deckLabelsFitAt880() {
        for width in [880.0, 1040, 1200, 2560] {
            let m = ConsoleMetrics(windowSize: CGSize(width: width, height: 600))
            let font = NSFont.systemFont(ofSize: m.font(m.keysOnOneRow ? 12.5 : 12), weight: .medium)
            let names = EditKeys.keys.map { $0.command.map { CommandRegistry.shared.command($0)?.shortTitle ?? "" } ?? "Effects…" }
            for (i, n) in names.enumerated() {
                let w = (n as NSString).size(withAttributes: [.font: font]).width
                let room = m.editKeys[i].width - (i == 1 ? 26 : 8)
                #expect(w <= room, "\(n) needs \(w) of \(room) at \(width)")
            }
            let caption = NSFont.systemFont(ofSize: m.font(10.5), weight: .medium)
            let spacing = m.recordKey.minX - m.playKey.minX
            for c in ["Pause", "Record", "Loop"] {
                #expect((c as NSString).size(withAttributes: [.font: caption]).width + 30 <= spacing, "\(c) at \(width)")
            }
        }
    }
}
