import CoreGraphics

/// All of the editor window's layout arithmetic in one pure value (UX rebuild §1.2).
///
/// From the top: the control bar (48), the toolbar (40), the workspace edge to edge, and a 44 pt bottom bar under
/// a 3 pt black seam. Expanding the console replaces the bottom bar with one row: an 8 pt gap, the 40 pt overview
/// strip, an 8 pt gap, the 104 pt deck row and a 12 pt bottom gutter (172 pt). Every size is in points at scale 1;
/// windows 2200 pt wide or wider draw the console at 1.15. Views read their frames from here and never compute
/// their own. The console's frames are in its content box: x from the left gutter, y from the top of the strip.
public struct ConsoleMetrics: Equatable, Sendable {
    // MARK: Fixed sizes

    public static let titleBarHeight: CGFloat = 48
    public static let workflowBarHeight: CGFloat = 40
    /// The bottom bar with Add Audio, the panel keys and the output.
    public static let bottomBarHeight: CGFloat = 44
    /// The side margin inside the bars and the expanded console.
    public static let gutter: CGFloat = 12
    /// The black seam between the timeline, the docks and the bars.
    public static let blockGap: CGFloat = 3
    public static let minimumWindow = CGSize(width: 880, height: 600)
    public static let defaultWindow = CGSize(width: 1200, height: 760)
    public static let minimumTimelineHeight: CGFloat = 200
    public static let minTarget: CGFloat = 24
    /// Windows at least this wide draw the console at `largeScale`.
    public static let largeWidth: CGFloat = 2200
    public static let largeScale: CGFloat = 1.15

    /// Unscaled sizes (points at scale 1).
    public enum U {
        public static let topGap: CGFloat = 8
        public static let strip: CGFloat = 40
        public static let stripGap: CGFloat = 8
        public static let deck: CGFloat = 104
        public static let bottomGutter: CGFloat = 12
        /// Strip plus gap plus deck: the height of the content box.
        public static let content: CGFloat = strip + stripGap + deck // 152
        public static let total: CGFloat = topGap + content + bottomGutter // 172
        public static let endKey: CGFloat = 28
        public static let endKeyInset: CGFloat = 6
        public static let bandGap: CGFloat = 8
        public static let band: CGFloat = 22
        public static let ruler: CGFloat = 12
        public static let zoneGap: CGFloat = 12
        public static let lcdMin: CGFloat = 248
        public static let lcdMax: CGFloat = 320
        public static let transport: CGFloat = 320
        /// Edit-key zone width from which the six keys fit on one row.
        public static let oneRowKeys: CGFloat = 482
        public static let trayInset: CGFloat = 3
        public static let keyGap: CGFloat = 2
        public static let oneRowTray: CGFloat = 40
        public static let twoRowKey: CGFloat = 34
        public static let twoRowTray: CGFloat = 76
        public static let status: CGFloat = 20
        public static let transportKey: CGFloat = 64
        public static let meterHeight: CGFloat = 64
        public static let knob: CGFloat = 32
    }

    // MARK: Classes

    public enum WidthClass: Int, Comparable, Sendable {
        case xs, s, m, l, xl
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        init(width: CGFloat) {
            switch width {
            case ..<1040: self = .xs
            case ..<1360: self = .s
            case ..<1728: self = .m
            case ..<2200: self = .l
            default: self = .xl
            }
        }
    }

    // MARK: Values

    public let windowSize: CGSize
    /// Points per unscaled point: 1, or 1.15 from 2200 pt wide.
    public let s: CGFloat
    public let widthClass: WidthClass
    /// The console is open; otherwise the bottom bar shows.
    public let consoleExpanded: Bool
    /// Below 700 pt high, bottom panels open as drawers.
    public let isShort: Bool
    /// Height of the whole console block (gap, strip, gap, deck, gutter).
    public let consoleHeight: CGFloat
    /// Height of the content box (strip, gap, deck).
    public let contentHeight: CGFloat
    /// Height between the workflow bar and the console.
    public let workspaceHeight: CGFloat
    /// Width of the console's content box (the window minus the gutters).
    public let contentWidth: CGFloat

    // Strip
    public let strip: CGRect
    public let startKey: CGRect
    public let endKey: CGRect
    public let band: CGRect
    public let rulerRow: CGRect

    // Deck
    public let deck: CGRect
    public let lcd: CGRect
    /// Zone 2: the edit keys and the status line.
    public let editZone: CGRect
    public let keyTray: CGRect
    /// The six edit keys, in order: Split, Delete, Trim, Fade In, Fade Out, Effects.
    public let editKeys: [CGRect]
    /// True when the six keys are one row.
    public let keysOnOneRow: Bool
    public let statusLine: CGRect
    /// Zone 3, right-aligned.
    public let transport: CGRect
    public let playKey: CGRect
    public let recordKey: CGRect
    public let loopSwitch: CGRect
    public let meters: CGRect
    public let masterKnob: CGRect
    /// Centre line of the labels under the transport controls.
    public let transportLabelY: CGFloat

    /// Side panels open as a drawer over the timeline (XS).
    public var sidePanelsAsDrawer: Bool { widthClass == .xs }
    /// Bottom panels open as a drawer when a docked bottom panel would get under 180 pt (P-02).
    public var bottomPanelsAsDrawer: Bool { bottomDockMaxHeight < Self.bottomDockMinHeight }
    public static let bottomDockMinHeight: CGFloat = 180
    /// The tallest a docked bottom panel may be: 360, or less so the timeline keeps 200 pt.
    public var bottomDockMaxHeight: CGFloat { min(360, workspaceHeight - Self.minimumTimelineHeight - Self.blockGap) }
    /// The height of the bottom drawer.
    public var bottomDrawerHeight: CGFloat { min(240, max(workspaceHeight - 60, 120)) }
    public var trackHeaderDefaultWidth: CGFloat { widthClass == .xs ? 220 : 300 }
    public var sidePanelMaxWidth: CGFloat { widthClass >= .l ? 480 : 420 }

    /// A size in unscaled points, in points.
    public func u(_ value: CGFloat) -> CGFloat { value * s }
    /// A deck font size in points, never under 10.
    public func font(_ size: CGFloat) -> CGFloat { max(size * s, 10) }

    // MARK: Pure rules, tested on their own

    public static func scale(forWidth w: CGFloat) -> CGFloat { w >= largeWidth ? largeScale : 1 }

    /// The LCD grows from 248 pt at the minimum window to 320 pt.
    public static func lcdWidth(contentWidth cw: CGFloat, scale s: CGFloat) -> CGFloat {
        let base = minimumWindow.width - 2 * gutter
        return min(max(U.lcdMin + (cw / s - base) * 0.25, U.lcdMin), U.lcdMax) * s
    }

    public static func keysFitOneRow(zoneWidth w: CGFloat, scale s: CGFloat) -> Bool { w / s >= U.oneRowKeys }

    // MARK: Init

    public init(windowSize size: CGSize, compactConsole: Bool = false) {
        let W = max(size.width, 1), H = max(size.height, 1)
        windowSize = size
        let s = Self.scale(forWidth: W)
        self.s = s
        widthClass = WidthClass(width: W)
        isShort = H < 700
        consoleExpanded = !compactConsole
        consoleHeight = compactConsole ? Self.bottomBarHeight + Self.blockGap : U.total * s
        contentHeight = U.content * s
        workspaceHeight = H - Self.titleBarHeight - Self.workflowBarHeight - consoleHeight
        let cw = max(W - 2 * Self.gutter, 0)
        contentWidth = cw

        // Strip: start key, band and ruler, end key.
        let stripH = U.strip * s
        strip = CGRect(x: 0, y: 0, width: cw, height: stripH)
        let k = U.endKey * s
        startKey = CGRect(x: U.endKeyInset * s, y: (stripH - k) / 2, width: k, height: k)
        endKey = CGRect(x: cw - U.endKeyInset * s - k, y: (stripH - k) / 2, width: k, height: k)
        let bandX = startKey.maxX + U.bandGap * s
        let bandW = max(endKey.minX - U.bandGap * s - bandX, 10)
        let top = (stripH - (U.band + U.ruler) * s) / 2
        band = CGRect(x: bandX, y: top, width: bandW, height: U.band * s)
        rulerRow = CGRect(x: bandX, y: band.maxY, width: bandW, height: U.ruler * s)

        // Deck row: LCD, edit zone, transport.
        let deckY = (U.strip + U.stripGap) * s
        let deckH = U.deck * s
        deck = CGRect(x: 0, y: deckY, width: cw, height: deckH)
        let lcdW = Self.lcdWidth(contentWidth: cw, scale: s)
        lcd = CGRect(x: 0, y: deckY, width: lcdW, height: deckH)
        let tW = U.transport * s
        transport = CGRect(x: cw - tW, y: deckY, width: tW, height: deckH)
        let gap = U.zoneGap * s
        let zoneX = lcd.maxX + gap
        let zoneW = max(transport.minX - gap - zoneX, 0)
        editZone = CGRect(x: zoneX, y: deckY, width: zoneW, height: deckH)
        let statusH = U.status * s
        statusLine = CGRect(x: zoneX, y: deckY + deckH - statusH, width: zoneW, height: statusH)
        let oneRow = Self.keysFitOneRow(zoneWidth: zoneW, scale: s)
        keysOnOneRow = oneRow
        let inset = U.trayInset * s, kg = U.keyGap * s
        let above = deckH - statusH
        if oneRow {
            let trayH = U.oneRowTray * s
            let tray = CGRect(x: zoneX, y: deckY + (above - trayH) / 2, width: zoneW, height: trayH)
            keyTray = tray
            let kw = (zoneW - 2 * inset - 5 * kg) / 6
            editKeys = (0..<6).map { i in
                CGRect(x: tray.minX + inset + CGFloat(i) * (kw + kg), y: tray.minY + inset, width: kw, height: trayH - 2 * inset)
            }
        } else {
            let trayH = U.twoRowTray * s
            let tray = CGRect(x: zoneX, y: deckY + max((above - trayH) / 2, 0), width: zoneW, height: trayH)
            keyTray = tray
            let kh = U.twoRowKey * s
            let kw = (zoneW - 2 * inset - 2 * kg) / 3
            let rowGap = trayH - 2 * inset - 2 * kh
            editKeys = (0..<6).map { i in
                let row = CGFloat(i / 3), col = CGFloat(i % 3)
                return CGRect(x: tray.minX + inset + col * (kw + kg), y: tray.minY + inset + row * (kh + rowGap), width: kw, height: kh)
            }
        }

        // Transport: Play, Record, Loop, then the meters and the MASTER knob.
        let sp = U.transportKey * s
        let sy = deckY + 6 * s
        playKey = CGRect(x: transport.minX + 4 * s, y: sy, width: sp, height: sp)
        recordKey = CGRect(x: playKey.maxX + 16 * s, y: sy, width: sp, height: sp)
        loopSwitch = CGRect(x: recordKey.maxX + 16 * s, y: sy + (sp - 24 * s) / 2, width: 48 * s, height: 24 * s)
        meters = CGRect(x: loopSwitch.maxX + 18 * s, y: sy, width: 16 * s, height: U.meterHeight * s)
        let kn = U.knob * s
        masterKnob = CGRect(x: transport.maxX - 4 * s - 52 * s + (52 * s - kn) / 2, y: sy + (sp - kn) / 2, width: kn, height: kn)
        transportLabelY = sy + sp + 14 * s
    }

    /// A frame grown (around its centre) to the 24 pt minimum pointer target.
    public static func target(_ r: CGRect) -> CGRect {
        let w = max(r.width, minTarget), h = max(r.height, minTarget)
        return CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
    }
}
