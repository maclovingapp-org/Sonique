import SoniqueCore
import CoreGraphics
import Foundation

/// Dockable panels (View menu toggles; saved in Workspaces).
public enum PanelKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case effectsRack, inspector, labels, history, mixer, analysis, loudness, macros, scriptConsole, playAtSpeed, karaoke, meters
    /// Measurement tools that need the selection to change while they are open.
    case contrast, plotSpectrum, noiseProfile

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .effectsRack: "Track Effects"
        case .inspector: "Inspector"
        case .labels: "Markers"
        case .history: "History"
        case .mixer: "Mixer"
        case .analysis: "Analysis"
        case .loudness: "Loudness"
        case .macros: "Macros"
        case .scriptConsole: "Script Console"
        case .playAtSpeed: "Play at Speed"
        case .karaoke: "Lyrics"
        case .meters: "Meters"
        case .contrast: "Contrast"
        case .plotSpectrum: "Spectrum"
        case .noiseProfile: "Noise Profile"
        }
    }

    public var systemImage: String {
        switch self {
        case .effectsRack: "slider.horizontal.3"
        case .inspector: "info.circle"
        case .labels: "flag"
        case .history: "clock.arrow.circlepath"
        case .mixer: "slider.vertical.3"
        case .analysis: "waveform.path.ecg"
        case .loudness: "gauge.with.dots.needle.67percent"
        case .macros: "list.bullet.rectangle"
        case .scriptConsole: "chevron.left.forwardslash.chevron.right"
        case .playAtSpeed: "gauge.with.needle"
        case .karaoke: "music.mic"
        case .meters: "chart.bar.fill"
        case .contrast: "circle.lefthalf.filled"
        case .plotSpectrum: "chart.bar.xaxis"
        case .noiseProfile: "waveform.badge.minus"
        }
    }

    /// Advanced panels can move between docks or float; everyday panels keep their dock (P-10).
    public var canMove: Bool { isAdvanced }

    /// Where the panel docks by default.
    public var defaultDock: PanelDock {
        switch self {
        case .effectsRack, .inspector, .labels, .history, .macros, .loudness, .contrast, .noiseProfile: .trailing
        case .mixer, .analysis, .scriptConsole, .playAtSpeed, .karaoke, .plotSpectrum: .bottom
        case .meters: .floating
        }
    }
}

public enum PanelDock: String, Codable, Sendable, CaseIterable {
    case trailing, bottom, floating

    /// "Move to Side", "Move to Bottom", "Float".
    public var moveTitle: String {
        switch self {
        case .trailing: "Move to Side"
        case .bottom: "Move to Bottom"
        case .floating: "Float"
        }
    }
}

/// Which panels are open and where. Saved with the project (P-03).
public struct PanelLayout: Codable, Hashable, Sendable {
    public var visible: Set<PanelKind> = []
    public var docks: [PanelKind: PanelDock] = [:]
    public var trailingSelection: PanelKind = .inspector
    public var bottomSelection: PanelKind = .mixer
    /// Side dock width (280 to 420, 480 on large windows) and bottom dock height (180 to 360).
    public var trailingWidth: Double = 320
    public var bottomHeight: Double = 240
    /// Where floating panels sit (window coordinates).
    public var floatingFrames: [PanelKind: CGRect] = [:]
    /// Docks the window shows as drawers right now (set by the window from its size; not saved).
    public var drawerDocks: Set<PanelDock> = []
    /// Drawers hidden by Esc or a click in the timeline; their tabs stay for next time (P-07; not saved).
    public var collapsed: Set<PanelDock> = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case visible, docks, trailingSelection, bottomSelection, trailingWidth, bottomHeight, floatingFrames
    }

    /// Layouts saved before a key existed (workspaces) decode with defaults for it.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PanelLayout()
        visible = (try? c.decodeIfPresent(Set<PanelKind>.self, forKey: .visible)) ?? d.visible
        docks = (try? c.decodeIfPresent([PanelKind: PanelDock].self, forKey: .docks)) ?? d.docks
        trailingSelection = (try? c.decodeIfPresent(PanelKind.self, forKey: .trailingSelection)) ?? d.trailingSelection
        bottomSelection = (try? c.decodeIfPresent(PanelKind.self, forKey: .bottomSelection)) ?? d.bottomSelection
        trailingWidth = (try? c.decodeIfPresent(Double.self, forKey: .trailingWidth)) ?? d.trailingWidth
        bottomHeight = (try? c.decodeIfPresent(Double.self, forKey: .bottomHeight)) ?? d.bottomHeight
        floatingFrames = (try? c.decodeIfPresent([PanelKind: CGRect].self, forKey: .floatingFrames)) ?? d.floatingFrames
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(visible, forKey: .visible)
        try c.encode(docks, forKey: .docks)
        try c.encode(trailingSelection, forKey: .trailingSelection)
        try c.encode(bottomSelection, forKey: .bottomSelection)
        try c.encode(trailingWidth, forKey: .trailingWidth)
        try c.encode(bottomHeight, forKey: .bottomHeight)
        try c.encode(floatingFrames, forKey: .floatingFrames)
    }

    // MARK: Saved with the project

    /// The layout as the project saves it.
    public var saved: SavedPanelLayout {
        SavedPanelLayout(visible: PanelKind.allCases.filter { visible.contains($0) }.map(\.rawValue),
                         docks: Dictionary(uniqueKeysWithValues: docks.filter { $0.key.canMove }.map { ($0.key.rawValue, $0.value.rawValue) }),
                         sideSelection: trailingSelection.rawValue, bottomSelection: bottomSelection.rawValue,
                         sideWidth: trailingWidth, bottomHeight: bottomHeight,
                         floating: Dictionary(uniqueKeysWithValues: floatingFrames.map { ($0.key.rawValue, [$0.value.minX, $0.value.minY, $0.value.width, $0.value.height]) }))
    }

    /// A layout read back from a project. Names this version does not know are skipped.
    public init(saved s: SavedPanelLayout) {
        self.init()
        visible = Set(s.visible.compactMap(PanelKind.init(rawValue:)))
        for (k, v) in s.docks {
            if let p = PanelKind(rawValue: k), p.canMove, let d = PanelDock(rawValue: v) { docks[p] = d }
        }
        if let v = s.sideSelection.flatMap(PanelKind.init(rawValue:)) { trailingSelection = v }
        if let v = s.bottomSelection.flatMap(PanelKind.init(rawValue:)) { bottomSelection = v }
        trailingWidth = min(max(s.sideWidth, 280), 480)
        bottomHeight = min(max(s.bottomHeight, 180), 360)
        for (k, f) in s.floating where f.count == 4 {
            if let p = PanelKind(rawValue: k) { floatingFrames[p] = CGRect(x: f[0], y: f[1], width: f[2], height: f[3]) }
        }
    }

    /// What the window animates on: opening, closing and moving panels, not dragging a size (P-08).
    public var animationKey: [String] {
        PanelKind.allCases.filter { visible.contains($0) }.map { "\($0.rawValue).\(dock(of: $0).rawValue)" } + collapsed.map(\.rawValue).sorted()
    }

    // MARK: Showing and hiding

    /// Moves a panel to another dock and shows it there (advanced panels only, P-10).
    public mutating func move(_ p: PanelKind, to dock: PanelDock) {
        guard p.canMove else { return }
        let from = self.dock(of: p)
        docks[p] = dock
        visible.remove(p)
        // The dock it left shows its next panel in front.
        if let next = panels(in: from).first {
            if from == .trailing && trailingSelection == p { trailingSelection = next }
            if from == .bottom && bottomSelection == p { bottomSelection = next }
        }
        show(p)
    }

    /// Everyday panels stay in their own dock (P-10); advanced ones can move.
    public func dock(of p: PanelKind) -> PanelDock { p.canMove ? (docks[p] ?? p.defaultDock) : p.defaultDock }

    public func isVisible(_ p: PanelKind) -> Bool { visible.contains(p) }

    /// Visible, in front of its dock and not in a hidden drawer (a floating panel is always in front).
    public func isInFront(_ p: PanelKind) -> Bool {
        guard visible.contains(p) else { return false }
        let d = dock(of: p)
        if collapsed.contains(d) && drawerDocks.contains(d) { return false }
        switch d {
        case .trailing: return trailingSelection == p
        case .bottom: return bottomSelection == p
        case .floating: return true
        }
    }

    /// Three states (P-04): hidden shows it in front; behind another tab (or in a hidden drawer) brings it
    /// forward; in front hides it.
    public mutating func toggle(_ p: PanelKind) {
        if isInFront(p) { visible.remove(p) } else { show(p) }
    }

    /// Shows a panel in front of its dock. In drawer mode one drawer at a time (P-06).
    public mutating func show(_ p: PanelKind) {
        visible.insert(p)
        let d = dock(of: p)
        switch d {
        case .trailing: trailingSelection = p
        case .bottom: bottomSelection = p
        case .floating: break
        }
        collapsed.remove(d)
        if drawerDocks.contains(d) {
            for other in drawerDocks where other != d { collapsed.insert(other) }
        }
    }

    /// Esc or a click in the timeline: hides the open drawers and keeps their tabs. Returns true if one was open.
    @discardableResult
    public mutating func collapseDrawers() -> Bool {
        let open = drawerDocks.filter { d in !collapsed.contains(d) && !panels(in: d).isEmpty }
        collapsed.formUnion(open)
        return !open.isEmpty
    }

    /// A drawer that is showing (in drawer mode, with panels, not collapsed).
    public func drawerIsOpen(_ d: PanelDock) -> Bool { drawerDocks.contains(d) && !collapsed.contains(d) && !panels(in: d).isEmpty }

    public func panels(in d: PanelDock) -> [PanelKind] { PanelKind.allCases.filter { visible.contains($0) && dock(of: $0) == d } }
    public var trailingPanels: [PanelKind] { panels(in: .trailing) }
    public var bottomPanels: [PanelKind] { panels(in: .bottom) }
    public var floatingPanels: [PanelKind] { panels(in: .floating) }
}

/// Modal sheets a document can show.
public enum DocumentSheet: Identifiable, Equatable {
    case effect(id: String, mode: EffectSheetMode)
    case export(ExportScope)
    case share
    case exportMultiple
    case metadata
    case labelEditor
    case splitAtSilences(detach: Bool)
    case timerRecord
    case latency
    case resample
    case rawImport(URL)
    case projectRate
    case tempo
    case analysisReport(id: UUID)
    case transcribe
    case audioUnit(effectInstanceID: UUID)

    public var id: String {
        switch self {
        case let .effect(id, mode): "effect.\(id).\(mode)"
        case let .export(s): "export.\(s)"
        case .share: "share"
        case .exportMultiple: "exportMultiple"
        case .metadata: "metadata"
        case .labelEditor: "labelEditor"
        case let .splitAtSilences(d): "silences.\(d)"
        case .timerRecord: "timerRecord"
        case .latency: "latency"
        case .resample: "resample"
        case let .rawImport(u): "raw.\(u.path)"
        case .projectRate: "projectRate"
        case .tempo: "tempo"
        case let .analysisReport(id): "report.\(id)"
        case .transcribe: "transcribe"
        case let .audioUnit(id): "au.\(id)"
        }
    }
}

public enum EffectSheetMode: String, Sendable { case apply, addToRack, editRack }
public enum ExportScope: String, Sendable, CaseIterable { case project, selection, tracks }
