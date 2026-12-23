import CoreGraphics
import Testing
@testable import SoniqueUI

/// The console's layout rules (UX rebuild §1.2): one row of about 172 pt at every window size, scale 1 below
/// 2200 pt wide and 1.15 from there, the six edit keys at every width, nothing overlapping, every target at least
/// 24 pt.
struct ConsoleMetricsTests {
    static let sizes: [CGSize] = [CGSize(width: 880, height: 600), CGSize(width: 1040, height: 680), CGSize(width: 1200, height: 760),
                                  CGSize(width: 1440, height: 900), CGSize(width: 1728, height: 1117), CGSize(width: 2200, height: 1300),
                                  CGSize(width: 2560, height: 1440)]

    @Test func theConsoleIs172PointsAndScalesOnlyFrom2200() {
        for size in [CGSize(width: 880, height: 600), CGSize(width: 1200, height: 760), CGSize(width: 1440, height: 900), CGSize(width: 1728, height: 1117)] {
            let m = ConsoleMetrics(windowSize: size)
            #expect(abs(m.consoleHeight - 172) <= 2, "\(size): \(m.consoleHeight)")
            #expect(m.s == 1)
        }
        #expect(ConsoleMetrics(windowSize: CGSize(width: 2199, height: 1300)).s == 1)
        let big = ConsoleMetrics(windowSize: CGSize(width: 2200, height: 1300))
        #expect(big.s == 1.15 && abs(big.consoleHeight - 172 * 1.15) < 0.01)
        #expect(ConsoleMetrics.U.total == 172)
    }

    @Test func framesStayInsideTheConsole() {
        for size in Self.sizes {
            let m = ConsoleMetrics(windowSize: size)
            let box = CGRect(x: 0, y: 0, width: m.contentWidth, height: m.contentHeight).insetBy(dx: -0.5, dy: -0.5)
            let frames = [m.strip, m.startKey, m.endKey, m.band, m.rulerRow, m.deck, m.lcd, m.editZone, m.keyTray, m.statusLine,
                          m.transport, m.playKey, m.recordKey, m.loopSwitch, m.meters, m.masterKnob] + m.editKeys
            for f in frames { #expect(box.contains(f), "\(f) outside \(box) at \(size)") }
            for k in m.editKeys { #expect(m.keyTray.insetBy(dx: -0.5, dy: -0.5).contains(k), "key \(k) outside its tray at \(size)") }
            for f in [m.playKey, m.recordKey, m.loopSwitch, m.meters, m.masterKnob] {
                #expect(m.transport.insetBy(dx: -0.5, dy: -0.5).contains(f), "\(f) outside the transport at \(size)")
            }
        }
    }

    @Test func noTwoFramesOverlap() {
        for size in Self.sizes {
            let m = ConsoleMetrics(windowSize: size)
            let zones = [m.lcd, m.editZone, m.transport]
            for i in zones.indices { for j in zones.indices where i < j { #expect(!zones[i].insetBy(dx: 0.5, dy: 0.5).intersects(zones[j]), "zones \(i) \(j) at \(size)") } }
            let keys = m.editKeys
            for i in keys.indices { for j in keys.indices where i < j { #expect(!keys[i].insetBy(dx: 0.5, dy: 0.5).intersects(keys[j]), "keys \(i) \(j) at \(size)") } }
            let t = [m.playKey, m.recordKey, m.loopSwitch, m.meters, m.masterKnob]
            for i in t.indices { for j in t.indices where i < j { #expect(!t[i].insetBy(dx: 0.5, dy: 0.5).intersects(t[j]), "transport \(i) \(j) at \(size)") } }
            #expect(!m.keyTray.insetBy(dx: 0.5, dy: 0.5).intersects(m.statusLine), "keys over the status line at \(size)")
        }
    }

    /// No key ever disappears with window width: all six exist at every width from 880 to 2560 in 40 pt steps.
    @Test func allSixEditKeysAtEveryWidth() {
        for w in stride(from: 880.0, through: 2560, by: 40) {
            let m = ConsoleMetrics(windowSize: CGSize(width: w, height: 760))
            #expect(m.editKeys.count == 6)
            #expect(m.editKeys.allSatisfy { $0.width >= 70 && $0.height >= 24 }, "\(w): \(m.editKeys.map(\.width))")
        }
    }

    /// The width check of §1.2: at 880 pt the LCD is 248, transport 320, gaps 24, so the keys get 264 pt and are
    /// two rows of three of about 82 pt; at 1200 pt they are one row.
    @Test func theWidthCheckOfTheBrief() {
        let small = ConsoleMetrics(windowSize: CGSize(width: 880, height: 600))
        #expect(small.contentWidth == 856)
        #expect(small.lcd.width == 248 && small.transport.width == 320)
        #expect(abs(small.editZone.width - 264) < 0.5)
        #expect(!small.keysOnOneRow)
        #expect(abs(small.editKeys[0].width - 84) < 3, "\(small.editKeys[0].width)")
        #expect(small.keyTray.height == 76)
        let mid = ConsoleMetrics(windowSize: CGSize(width: 1200, height: 760))
        #expect(mid.keysOnOneRow && mid.keyTray.height == 40)
        #expect(mid.lcd.width >= 248 && mid.lcd.width <= 320)
    }

    @Test func theStripKeepsTheNeedleOffTheEndKeys() {
        for size in Self.sizes {
            let m = ConsoleMetrics(windowSize: size)
            #expect(m.band.minX > m.startKey.maxX && m.band.maxX < m.endKey.minX)
            #expect(m.strip.height == 40 * m.s && m.band.height == 22 * m.s && m.rulerRow.height == 12 * m.s)
            #expect(m.startKey.width == 28 * m.s)
        }
    }

    @Test func targetsAreAtLeast24Points() {
        for size in Self.sizes {
            let m = ConsoleMetrics(windowSize: size)
            for r in m.editKeys + [m.startKey, m.endKey, m.playKey, m.recordKey, m.loopSwitch, m.masterKnob] {
                let t = ConsoleMetrics.target(r)
                #expect(t.width >= 24 && t.height >= 24)
            }
            #expect(m.playKey.width == 64 * m.s && m.recordKey.width == 64 * m.s)
        }
    }

    /// The timeline keeps room: at 880×600 the lanes get at least 270 pt (D-01).
    @MainActor @Test func workspaceKeepsRoomForTheTimeline() {
        let m = ConsoleMetrics(windowSize: CGSize(width: 880, height: 600))
        let lanes = m.workspaceHeight - TimeRulerView.height - TimelineTray.footerHeight
        #expect(lanes >= 270, "\(lanes)")
        for size in Self.sizes { #expect(ConsoleMetrics(windowSize: size).workspaceHeight >= ConsoleMetrics.minimumTimelineHeight) }
    }

    @Test func widthAndHeightClasses() {
        #expect(ConsoleMetrics(windowSize: CGSize(width: 880, height: 600)).widthClass == .xs)
        #expect(ConsoleMetrics(windowSize: CGSize(width: 1200, height: 760)).widthClass == .s)
        #expect(ConsoleMetrics(windowSize: CGSize(width: 2560, height: 1440)).widthClass == .xl)
        #expect(ConsoleMetrics(windowSize: CGSize(width: 880, height: 600)).isShort)
        #expect(!ConsoleMetrics(windowSize: CGSize(width: 1200, height: 760)).isShort)
    }
}
