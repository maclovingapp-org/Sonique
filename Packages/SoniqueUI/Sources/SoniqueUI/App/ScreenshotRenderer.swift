#if DEBUG
import AppKit
import SoniqueRender
import SwiftUI

/// Debug only: draws Sonique's windows to PNG files without showing them on screen, taking focus or
/// activating the app. Windows are placed far outside every display and only report themselves as key,
/// so controls draw in their active colours. Used by the hosted tests that make listing screenshots.
@MainActor
public enum ScreenshotRenderer {
    /// A window that can sit outside the screens and draws as if it were key and main.
    final class OffscreenWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    /// Far away from any display arrangement.
    static let offscreenOrigin = NSPoint(x: -40_000, y: -40_000)

    /// Makes an offscreen window with the standard titled style, sized to `size` (content).
    public static func makeWindow(size: CGSize, appearance: NSAppearance.Name,
                                  style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]) -> NSWindow {
        Noir.glassMode = .drawn
        let window = OffscreenWindow(contentRect: NSRect(origin: offscreenOrigin, size: size), styleMask: style, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        return window
    }

    /// Lets SwiftUI and AppKit lay out and draw (no window ever comes to the front).
    public static func settle(_ window: NSWindow, seconds: TimeInterval) {
        window.setFrameOrigin(offscreenOrigin)
        window.orderBack(nil)
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        // No control shows a keyboard focus ring in review images.
        window.makeFirstResponder(nil)
    }

    /// Draws the whole window (title bar and toolbar included), with Metal timelines swapped for their
    /// offscreen render.
    public static func capture(_ window: NSWindow) -> NSBitmapImageRep? {
        guard let frameView = window.contentView?.superview else { return nil }
        let swaps = swapMetal(in: frameView)
        defer {
            for (metal, image) in swaps {
                image.removeFromSuperview()
                metal.isHidden = false
            }
        }
        frameView.layoutSubtreeIfNeeded()
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { return nil }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        return rep
    }

    /// Renders a project window for `model` at `size` and returns the image.
    public static func projectWindow(model: DocumentModel, size: CGSize, appearance: NSAppearance.Name, expandedConsole: Bool = false, settle seconds: TimeInterval = 2) async -> NSBitmapImageRep? {
        let window = makeWindow(size: size, appearance: appearance)
        let hosting = NSHostingController(rootView: ProjectWindowView(model: model, expandedConsole: expandedConsole))
        hosting.sceneBridgingOptions = [.title]
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        window.setContentSize(size)
        settle(window, seconds: seconds)
        await prepareTimelines(in: window)
        let rep = capture(window)
        window.orderOut(nil)
        window.contentViewController = nil
        return rep
    }

    /// Writes a PNG.
    public static func write(_ rep: NSBitmapImageRep, to url: URL) throws {
        guard let data = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url)
    }

    /// Waits (up to 30 s) for every timeline's Metal pipelines, then rebuilds each scene at its final size.
    static func prepareTimelines(in window: NSWindow) async {
        guard let root = window.contentView?.superview else { return }
        var areas: [TrackAreaView] = []
        func collect(_ v: NSView) {
            if let a = v as? TrackAreaView { areas.append(a) }
            v.subviews.forEach(collect)
        }
        collect(root)
        let deadline = Date().addingTimeInterval(30)
        // Yield the main actor (the pipelines finish loading on it).
        while Date() < deadline, !areas.allSatisfy(\.metalView.isReady) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        for area in areas {
            area.layoutSubtreeIfNeeded()
            area.refresh()
        }
        try? await Task.sleep(for: .milliseconds(800))
    }

    private static func swapMetal(in root: NSView) -> [(NSView, NSView)] {
        var result: [(NSView, NSView)] = []
        func visit(_ view: NSView) {
            if let metal = view as? TimelineMetalView, let parent = metal.superview, !metal.isHidden {
                if let cg = metal.offscreenImage(scale: root.window?.backingScaleFactor ?? 2) {
                    let image = NSImageView(frame: metal.frame)
                    image.image = NSImage(cgImage: cg, size: metal.bounds.size)
                    image.imageScaling = .scaleAxesIndependently
                    parent.addSubview(image, positioned: .above, relativeTo: metal)
                    metal.isHidden = true
                    result.append((metal, image))
                }
                return
            }
            for sub in view.subviews { visit(sub) }
        }
        visit(root)
        return result
    }
}
#endif

#if DEBUG
import SoniqueCore

public extension ScreenshotRenderer {
    /// A document sheet's content, for review screenshots.
    static func sheet(_ sheet: DocumentSheet, model: DocumentModel) -> some View {
        DocumentSheetHost(model: model, sheet: sheet)
    }

    /// The Quick Start demo as a standalone document (synthesized music bed, a voice track and chapter
    /// labels): sample data only, no audio engine, never the microphone.
    static func demoDocument(settings: AppSettings) throws -> DocumentModel {
        let blocks = try BlockStore.temporary()
        let rate = 48_000.0
        let bed = try DemoAudio.musicBed(rate: rate).map { try blocks.writeSequence($0) }
        let voice = try blocks.writeSequence(DemoAudio.voice(rate: rate))
        var music = Track.audio(name: "Music", channels: 2, color: .blue)
        music.gainDB = -6
        music.clips = [Clip(name: "Music", start: 0, sampleRate: rate, channels: bed)]
        var v = Track.audio(name: "Voice", channels: 1, color: .green)
        v.clips = [Clip(name: "Voice", start: 4, sampleRate: rate, channels: [voice])]
        var labels = Track.labels(name: "Chapters")
        labels.labels = DemoAudio.chapters.map { Label(start: $0.0 + 4, end: $0.1 + 4, text: $0.2) }
        var project = Project(sampleRate: rate, tracks: [v, music, labels])
        project.metadata.title = "Interview, Episode 12"
        project.metadata.artist = "Sonique"
        let model = DocumentModel(store: ProjectStore(project: project, blocks: blocks), settings: settings, startEngine: false)
        model.displayName = "Interview, Episode 12"
        return model
    }
}
#endif
