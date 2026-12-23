import AppKit
import Observation
import SwiftUI

/// Sonique's design system: a studio on a dark, flat surface, after Logic Pro for iPad.
///
/// Bars and panels are neutral greys one step apart, keys are small rounded rectangles gathered in trays,
/// and the content carries the colour: regions, track icons and meters. In the chrome a colour always means
/// something: green is playing, red is recording, gold is the loop, yellow is solo, blue is mute and the one
/// main action. Type is San Francisco in sentence case. Sonique is always dark.
///
/// Every colour, radius, size and font in the app comes from here.
public enum Noir {
    // MARK: Surfaces (from the back to the front)

    /// Behind the regions, and the gaps between the parts of the window.
    public static let lane = Color(hex: 0x0F0F11)
    /// Track headers, panels, lists and other content areas.
    public static let tray = Color(hex: 0x18181A)
    /// Window bars and sidebars.
    public static let body = Color(hex: 0x252528)
    /// Sheets, popovers, Settings and Help: darker than the cards on them.
    public static let sheet = Color(hex: 0x1C1C1F)
    /// Rows and cards.
    public static let card = Color(hex: 0x29292D)
    public static let cardHover = Color(hex: 0x303034)
    public static let cardSelected = Color(hex: 0x333337)

    // MARK: Keys

    /// Keys on content areas (M, S, R on a track).
    public static let key = Color(hex: 0x2E2E32)
    public static let keyHover = Color(hex: 0x3A3A3F)
    /// The same keys on a selected row.
    public static let keyOnSelected = Color(hex: 0x414146)
    public static let keyPressed = Color(hex: 0x4A4A50)
    /// Keys on bars and sheets.
    public static let roundKey = Color(hex: 0x38383C)
    public static let roundKeyHover = Color(hex: 0x434348)
    /// The tray behind a group of keys, and the raised key inside it.
    public static let keyTray = Color(hex: 0x333337)
    public static let keyRaised = Color(hex: 0x5C5C63)
    /// A panel key whose panel is open.
    public static let keyOn = Color(hex: 0xBCBCC0)
    public static let keyOnPressed = Color(hex: 0xA4A4A9)
    /// Text and glyphs on `keyOn`, `warn` and `mute`.
    public static let keyOnInk = Color(hex: 0x0A0A0B)
    /// The one main action of a surface, and focus.
    public static let accent = Color(hex: 0x0A6CDB)
    public static let accentPressed = Color(hex: 0x085AB7)
    /// Text fields, pop-ups and value boxes.
    public static let field = Color(hex: 0x1B1B1D)
    public static let fieldRaised = Color(hex: 0x313135)

    // MARK: Ink

    /// Primary text and glyphs.
    public static let ink = Color(hex: 0xF5F5F7)
    /// Secondary text; lighter with Increase Contrast.
    public static var ink2: Color { theme.increaseContrast ? Color(hex: 0xD2D2D7) : Color(hex: 0xAEAEB4) }
    /// Decoration, tick marks, track numbers. Never the only carrier of meaning, never body text.
    public static let ink3 = Color(hex: 0x86868B)
    /// Outlines.
    public static var hairline: Color { theme.increaseContrast ? Color(hex: 0x7C7C82) : Color(hex: 0x3E3E43) }
    /// Separators between rows and strips.
    public static var line: Color { Color.white.opacity(theme.increaseContrast ? 0.24 : 0.08) }
    /// The gap between bars, panels and the workspace.
    public static let seam = Color.black

    // MARK: Colours with a meaning

    /// Recording: the record dot, armed tracks, the clip light. Nothing else is red.
    public static let record = Color(hex: 0xF03E33)
    public static let recordGlow = Color(hex: 0xFF6B61)
    /// Playing.
    public static let play = Color(hex: 0x12A13C)
    public static let playPressed = Color(hex: 0x0E8531)
    /// The loop: its key and its band in the ruler.
    public static let loop = Color(hex: 0xB08A00)
    public static let loopBand = Color(hex: 0xE0AE05)
    /// Solo, and warnings (always with a glyph or a word).
    public static let warn = Color(hex: 0xF5C518)
    /// Mute.
    public static let mute = Color(hex: 0x3FB8E0)
    /// The metronome key, and counting in.
    public static let countIn = Color(hex: 0x9A46B8)
    /// Good news, levels and knob arcs.
    public static let ok = Color(hex: 0x30D158)
    /// Keyboard focus ring.
    public static let focus = Color(hex: 0x6FB2FF)

    // MARK: Display and meters

    /// The time display.
    public static let lcd = Color(hex: 0x0C1116)
    public static let lcdInk = Color(hex: 0xDCEBFA)
    public static let lcdDim = Color(hex: 0x7F97AC)
    /// Digits that are still zero, and the lines between the display's cells.
    public static let lcdGhost = Color(hex: 0x2C3A47)
    /// Meters: green, then yellow from −12 dB, then red near 0 dB.
    public static let meterLit = Color(hex: 0x32D25B)
    public static let meterHot = Color(hex: 0xF2D024)
    public static let meterUnlit = Color(hex: 0x0D0D0E)
    /// Scale numbers beside faders and meters.
    public static let scaleInk = Color(hex: 0x8E8E93)
    /// Knobs, fader caps and slider thumbs.
    public static let knob = Color(hex: 0x68686C)
    public static let knobRing = Color(hex: 0x2B2B2E)
    public static let sliderTrack = Color(hex: 0x3C3C41)
    public static let faderCapTop = Color(hex: 0x7A7A7E)
    public static let faderCapBottom = Color(hex: 0x58585C)

    public static let recordNS = NSColor(srgbRed: 0xF0 / 255, green: 0x3E / 255, blue: 0x33 / 255, alpha: 1)
    public static let inkNS = NSColor(srgbRed: 0xF5 / 255, green: 0xF5 / 255, blue: 0xF7 / 255, alpha: 1)
    public static let warnNS = NSColor(srgbRed: 0xF5 / 255, green: 0xC5 / 255, blue: 0x18 / 255, alpha: 1)
    public static let keyOnInkNS = NSColor(srgbRed: 0x0A / 255, green: 0x0A / 255, blue: 0x0B / 255, alpha: 1)

    /// Border a card gets with Increase Contrast (none otherwise).
    public static var cardBorder: Color { theme.increaseContrast ? Color.white.opacity(0.22) : Color.clear }
    /// Border of a selected item.
    public static var selectedBorder: (color: Color, width: CGFloat) {
        theme.increaseContrast ? (ink, 1.5) : (Color.white.opacity(0.18), 1)
    }

    // MARK: Radii (the only ones that exist)

    /// Regions, key-hint caps and value boxes.
    public static let radiusTag: CGFloat = 4
    /// Keys and fields.
    public static let radiusKey: CGFloat = 6
    /// Key trays, cards, rows and multi-line text areas.
    public static let radiusCard: CGFloat = 8
    /// Panels that float over the timeline.
    public static let radiusPanel: CGFloat = 10
    /// Sheets and floating surfaces.
    public static let radiusSheet: CGFloat = 16

    /// The radius of a block inset inside a rounded tray, so the corners are concentric.
    public static func concentric(_ outer: CGFloat, inset: CGFloat) -> CGFloat { max(outer - inset, 0) }

    /// The shape of small tags and value boxes.
    public static var tagShape: RoundedRectangle { RoundedRectangle(cornerRadius: radiusTag, style: .continuous) }
    /// The shape of every key and field.
    public static var keyShape: RoundedRectangle { RoundedRectangle(cornerRadius: radiusKey, style: .continuous) }
    /// The shape of the tray behind a group of keys.
    public static var trayShape: RoundedRectangle { RoundedRectangle(cornerRadius: radiusCard, style: .continuous) }

    // MARK: Type

    /// Key labels, captions, units and read-outs: San Francisco with digits that line up.
    public static func label(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: max(size, 9), weight: weight).monospacedDigit()
    }

    /// Code: the script console and API names in Help.
    public static func code(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: max(size, 9), weight: weight, design: .monospaced)
    }

    /// SF at a fixed size (prefer the text styles below where one fits).
    public static func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// Sizes outside the bars.
    public static let captionSize: CGFloat = 11
    public static let keySize: CGFloat = 12.5
    /// SF body (13 pt, follows larger text).
    public static let bodyFont = Font.body
    /// Secondary SF line (11 pt).
    public static let detailFont = Font.subheadline
    /// Sheet titles (15 pt semibold).
    public static let sheetTitleFont = Font.title3.weight(.semibold)
    /// Page titles (20 pt semibold).
    public static let pageTitleFont = Font.system(size: 20, weight: .semibold)

    /// Control heights.
    public static let heightSmall: CGFloat = 22
    public static let heightRegular: CGFloat = 28
    public static let heightLarge: CGFloat = 34

    // MARK: Theme and materials

    /// Live appearance switches (Increase Contrast). Views that read a token through `theme` redraw
    /// when it changes.
    public static var theme: NoirTheme { NoirTheme.shared }

    /// How glass surfaces are drawn: real Liquid Glass, or a painted stand-in that looks like the
    /// references (used when capturing offscreen and when Reduce Transparency is on).
    public enum GlassMode: Sendable { case system, drawn }
    nonisolated(unsafe) public static var glassMode: GlassMode = .system

    /// Whether real glass is drawn right now.
    public static func glassActive(reduceTransparency: Bool) -> Bool {
        glassMode == .system && !reduceTransparency
    }
}

/// Observable appearance switches for the token set.
@Observable
public final class NoirTheme: @unchecked Sendable {
    public static let shared = NoirTheme()
    /// Stronger lines, borders and secondary ink (system setting or the in-app switch).
    public var increaseContrast = false
    init() {}
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

// MARK: - Surfaces

/// What a control sits on; keys pick their fill from it so they stay visible.
public enum NoirSurface: Sendable {
    case body, tray, card, floating
    /// A selected row, such as a selected track's header.
    case selected

    /// The fill of a key that is off.
    var keyFill: Color { self == .selected ? Noir.keyOnSelected : Noir.key }
}

extension EnvironmentValues {
    @Entry public var noirSurface: NoirSurface = .body
    /// Largest height a sheet may take (the window height minus 120).
    @Entry public var noirSheetMaxHeight: CGFloat = 640
}

/// Liquid Glass on one shape, or nothing when glass is off (the caller paints its stand-in).
struct NoirGlassModifier<S: Shape>: ViewModifier {
    let glass: Glass
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if Noir.glassActive(reduceTransparency: reduceTransparency) {
            content.glassEffect(glass, in: shape)
        } else {
            content
        }
    }
}

extension View {
    /// Real Liquid Glass in the app; nothing extra when glass is drawn (see `Noir.glassMode`).
    public func noirGlass(_ glass: Glass = .clear, in shape: some Shape) -> some View {
        modifier(NoirGlassModifier(glass: glass, shape: shape))
    }

    /// Floating surfaces (command palette, popovers, toasts, floating panels, the coach): dark glass
    /// over a dark fill so text stays legible, a 1 pt rim and one deep shadow.
    public func noirFloatingSurface<S: InsettableShape>(_ shape: S) -> some View {
        background(shape.fill(Color(hex: 0x2A2A2D, opacity: 0.94)))
            .noirGlass(.regular.tint(Color(hex: 0x2A2A2D, opacity: 0.6)), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(Noir.theme.increaseContrast ? 0.3 : 0.12), lineWidth: 1))
            .compositingGroup()
            .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
            .environment(\.noirSurface, .floating)
    }

    /// A content area: a panel, a list or the timeline.
    public func noirTray(radius: CGFloat = Noir.radiusPanel) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Noir.tray))
            .environment(\.noirSurface, .tray)
    }

    /// The grey tray behind one row of keys.
    public func noirKeyTrayBackground() -> some View {
        background(Noir.trayShape.fill(Noir.keyTray)).environment(\.noirSurface, .tray)
    }

    /// A card or a row inside a content area.
    public func noirCard(selected: Bool = false, radius: CGFloat = Noir.radiusCard) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let border = selected ? Noir.selectedBorder : (Noir.cardBorder, CGFloat(1))
        return background(shape.fill(selected ? Noir.cardSelected : Noir.card))
            .overlay(shape.strokeBorder(border.0, lineWidth: border.1))
            .environment(\.noirSurface, .card)
    }

    /// Captions and section titles.
    public func noirCaption(_ size: CGFloat = Noir.captionSize, color: Color = Noir.ink2, weight: Font.Weight = .medium) -> some View {
        font(Noir.label(size, weight)).foregroundStyle(color)
    }

    /// Window and sheet background.
    public func noirWindowBackground() -> some View {
        background(Noir.sheet.ignoresSafeArea())
    }

    /// Noir defaults for a whole screen: dark scheme, Noir keys, fields and switches, no system focus
    /// rings (every Noir control draws its own ring), and the contrast setting.
    public func noirScreen() -> some View {
        modifier(NoirScreenModifier())
    }

    /// The focus ring: 2 pt `focus`, 2 pt outside the control.
    public func noirFocusRing<S: Shape>(_ shape: S, isFocused: Bool) -> some View {
        overlay(shape.stroke(Noir.focus, lineWidth: 2).padding(-3).opacity(isFocused ? 1 : 0).allowsHitTesting(false))
    }
}

struct NoirScreenModifier: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, .dark)
            .tint(Noir.ink)
            .toggleStyle(NoirSwitchStyle())
            .buttonStyle(.noir)
            .textFieldStyle(.noir)
            .foregroundStyle(Noir.ink)
            .focusEffectDisabled()
            .onAppear { NoirTheme.syncContrast(system: contrast == .increased) }
            .onChange(of: contrast) { _, c in NoirTheme.syncContrast(system: c == .increased) }
    }
}

extension NoirTheme {
    /// Increase Contrast follows the system setting as well as the in-app switch.
    @MainActor static func syncContrast(system: Bool? = nil) {
        let sys = system ?? NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let on = sys || AppSettings.shared.prefs.interface.theme == .highContrast
        if shared.increaseContrast != on { shared.increaseContrast = on }
    }
}

/// Motion: presses 0.1 s ease-out, panel moves 0.24 s; with Reduce Motion, a 0.15 s fade only.
public enum Motion {
    public static let press = Animation.easeOut(duration: 0.1)
    public static let quick = Animation.easeOut(duration: 0.16)
    public static let standard = Animation.smooth(duration: 0.24)
    public static let panel = Animation.smooth(duration: 0.24)

    public static func adaptive(_ reduceMotion: Bool, _ animation: Animation = standard) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : animation
    }
}
