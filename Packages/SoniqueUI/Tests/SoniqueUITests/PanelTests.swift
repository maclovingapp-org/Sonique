import CoreGraphics
import Foundation
import Testing
@testable import SoniqueUI

/// Panel docks: sizes are saved, older layouts still load, panels move between docks, floating panels
/// stay inside the window.
@MainActor
struct PanelTests {
    @Test func dockSizesArePersisted() throws {
        var layout = PanelLayout()
        layout.trailingWidth = 404
        layout.bottomHeight = 300
        layout.show(.mixer)
        let back = try JSONDecoder().decode(PanelLayout.self, from: JSONEncoder().encode(layout))
        #expect(back.trailingWidth == 404)
        #expect(back.bottomHeight == 300)
        #expect(back.isVisible(.mixer))
    }

    @Test func olderLayoutsDecodeWithDefaults() throws {
        let json = #"{"visible":["inspector"],"docks":{},"trailingSelection":"inspector","bottomSelection":"mixer","trailingWidth":350,"bottomHeight":200}"#
        let l = try JSONDecoder().decode(PanelLayout.self, from: Data(json.utf8))
        #expect(l.trailingWidth == 350)
        #expect(l.floatingFrames.isEmpty)
        #expect(l.isVisible(.inspector))
    }

    @Test func movingAPanel() {
        var l = PanelLayout()
        l.show(.contrast)
        #expect(l.trailingPanels == [.contrast])
        l.move(.contrast, to: .bottom)
        #expect(l.bottomPanels == [.contrast])
        #expect(l.bottomSelection == .contrast)
        l.move(.contrast, to: .floating)
        #expect(l.floatingPanels == [.contrast])
        #expect(PanelDock.trailing.moveTitle == "Move to Side")
    }

    @Test func newMeasurementPanelsDock() {
        #expect(PanelKind.contrast.defaultDock == .trailing)
        #expect(PanelKind.plotSpectrum.defaultDock == .bottom)
        #expect(PanelKind.noiseProfile.defaultDock == .trailing)
    }

    @Test func floatingPanelsStayInsideTheWindow() {
        let window = CGSize(width: 880, height: 600)
        let far = FloatingPanel.clamp(CGRect(x: 2000, y: -300, width: 100, height: 4000), in: window)
        #expect(far.width >= 280 && far.height >= 200)
        #expect(far.minX >= 8 && far.maxX <= window.width - 8)
        #expect(far.minY >= 8 && far.maxY <= window.height - 8)
    }

    @Test func sidePanelLimitsFollowTheWindow() {
        #expect(ConsoleMetrics(windowSize: CGSize(width: 1200, height: 760)).sidePanelMaxWidth == 420)
        #expect(ConsoleMetrics(windowSize: CGSize(width: 1800, height: 1100)).sidePanelMaxWidth == 480)
        #expect(ConsoleMetrics(windowSize: CGSize(width: 880, height: 600)).sidePanelsAsDrawer)
        #expect(ConsoleMetrics(windowSize: CGSize(width: 1200, height: 640)).bottomPanelsAsDrawer)
        #expect(!ConsoleMetrics(windowSize: CGSize(width: 1200, height: 760)).bottomPanelsAsDrawer)
    }
}
