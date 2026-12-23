import AppKit
import SwiftUI

// Keys. A key is a small rounded rectangle; related keys share one tray. Keys pick their fill from the
// surface they sit on (`noirSurface`), so they stay one step lighter than it.

// MARK: - Labelled keys

/// The standard key: a rounded rectangle with a short label.
public struct NoirKeyStyle: ButtonStyle {
    public enum Role: Sendable { case standard, prominent, destructive }
    public enum Size: Sendable {
        case small, regular, large
        var height: CGFloat {
            switch self {
            case .small: Noir.heightSmall
            case .regular: Noir.heightRegular
            case .large: Noir.heightLarge
            }
        }
        var font: CGFloat { self == .small ? 11 : Noir.keySize }
        var padding: CGFloat {
            switch self {
            case .small: 10
            case .regular: 14
            case .large: 18
            }
        }
    }

    var role: Role
    var size: Size
    var isOn: Bool
    var expands: Bool

    public init(_ role: Role = .standard, size: Size = .regular, isOn: Bool = false, expands: Bool = false) {
        self.role = role
        self.size = size
        self.isOn = isOn
        self.expands = expands
    }

    public func makeBody(configuration: Configuration) -> some View {
        NoirKeyBody(configuration: configuration, style: self)
    }
}

private struct NoirKeyBody: View {
    let configuration: ButtonStyleConfiguration
    let style: NoirKeyStyle
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.controlSize) private var controlSize
    @Environment(\.noirSurface) private var surface
    @State private var hover = false

    private var size: NoirKeyStyle.Size {
        (controlSize == .small || controlSize == .mini) && style.size == .regular ? .small : style.size
    }

    var body: some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(Noir.label(size.font, style.role == .prominent ? .semibold : .medium))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, size.padding)
            .frame(maxWidth: style.expands ? .infinity : nil)
            .frame(height: size.height)
            .frame(minWidth: size.height)
            .foregroundStyle(style.role == .prominent ? Color.white : (style.isOn ? Noir.keyOnInk : Noir.ink))
            .background(Noir.keyShape.fill(fill(pressed: pressed)))
            .overlay(Noir.keyShape.strokeBorder(Noir.theme.increaseContrast ? Color.white.opacity(0.3) : .clear, lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Noir.keyShape)
            .noirFocusRing(Noir.keyShape, isFocused: isFocused)
            .onHover { hover = $0 && isEnabled }
            .animation(Motion.press, value: pressed)
    }

    private func fill(pressed: Bool) -> Color {
        if style.role == .prominent { return pressed ? Noir.accentPressed : Noir.accent }
        if style.isOn { return pressed ? Noir.keyOnPressed : Noir.keyOn }
        if pressed { return Noir.keyPressed }
        if surface == .body { return hover ? Noir.roundKeyHover : Noir.roundKey }
        return hover && surface != .selected ? Noir.keyHover : surface.keyFill
    }
}

extension ButtonStyle where Self == NoirKeyStyle {
    /// Standard key, 28 high.
    public static var noir: NoirKeyStyle { NoirKeyStyle() }
    /// The one main action of a surface (blue), 28 high.
    public static var noirProminent: NoirKeyStyle { NoirKeyStyle(.prominent) }
    /// The primary key in a sheet footer, 34 high.
    public static var noirPrimary: NoirKeyStyle { NoirKeyStyle(.prominent, size: .large) }
    /// A secondary key in a sheet footer, 34 high.
    public static var noirLarge: NoirKeyStyle { NoirKeyStyle(size: .large) }
    /// Destructive actions (they always confirm first).
    public static var noirDestructive: NoirKeyStyle { NoirKeyStyle(.destructive) }
    /// Small key, 22 high.
    public static var noirCompact: NoirKeyStyle { NoirKeyStyle(size: .small) }
}

// MARK: - Icon keys

/// A square icon key. A key that is on is light grey with a black glyph.
public struct NoirIconKeyStyle: ButtonStyle {
    var size: CGFloat
    var isOn: Bool
    /// No fill until hovered, for icons that sit directly on a bar.
    var isPlain: Bool
    public init(size: CGFloat = Noir.heightRegular, isOn: Bool = false, isPlain: Bool = false) {
        self.size = max(size, 24)
        self.isOn = isOn
        self.isPlain = isPlain
    }

    public func makeBody(configuration: Configuration) -> some View {
        NoirIconKeyBody(configuration: configuration, size: size, isOn: isOn, isPlain: isPlain)
    }
}

private struct NoirIconKeyBody: View {
    let configuration: ButtonStyleConfiguration
    let size: CGFloat
    let isOn: Bool
    let isPlain: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.noirSurface) private var surface
    @State private var hover = false

    var body: some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: size * 0.5, weight: .medium))
            .foregroundStyle(isOn ? Noir.keyOnInk : Noir.ink)
            .frame(width: size, height: size)
            .background(Noir.keyShape.fill(fill(pressed: pressed)))
            .overlay(Noir.keyShape.strokeBorder(Noir.theme.increaseContrast && !isPlain ? Color.white.opacity(0.3) : .clear, lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.35)
            .contentShape(Noir.keyShape)
            .noirFocusRing(Noir.keyShape, isFocused: isFocused)
            .onHover { hover = $0 && isEnabled }
            .animation(Motion.press, value: pressed)
    }

    private func fill(pressed: Bool) -> Color {
        if isOn { return pressed ? Noir.keyOnPressed : Noir.keyOn }
        if pressed { return Noir.keyPressed }
        if isPlain && !hover { return .clear }
        if surface == .body { return hover ? Noir.roundKeyHover : Noir.roundKey }
        return hover && surface != .selected ? Noir.keyHover : surface.keyFill
    }
}

// MARK: - Keys inside a tray

/// A key inside a tray (the editing modes, panel tabs, segments). Clear until hovered; the selected one is
/// raised and lighter.
public struct NoirTrayKeyStyle: ButtonStyle {
    var width: CGFloat?
    var height: CGFloat
    var isOn: Bool
    public init(width: CGFloat? = nil, height: CGFloat = Noir.heightSmall, isOn: Bool = false) {
        self.width = width
        self.height = height
        self.isOn = isOn
    }

    public func makeBody(configuration: Configuration) -> some View {
        NoirTrayKeyBody(configuration: configuration, style: self)
    }
}

private struct NoirTrayKeyBody: View {
    let configuration: ButtonStyleConfiguration
    let style: NoirTrayKeyStyle
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @State private var hover = false

    var body: some View {
        let pressed = configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: Noir.concentric(Noir.radiusCard, inset: 2), style: .continuous)
        let fill: Color = style.isOn ? Noir.keyRaised : (pressed ? Noir.keyPressed : (hover ? Color.white.opacity(0.07) : .clear))
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Noir.ink)
            .padding(.horizontal, style.width == nil ? 10 : 0)
            .frame(width: style.width, height: style.height)
            .frame(minWidth: 24)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(style.isOn && Noir.theme.increaseContrast ? Noir.ink : .clear, lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.35)
            .contentShape(shape)
            .noirFocusRing(shape, isFocused: isFocused)
            .onHover { hover = $0 && isEnabled }
            .animation(Motion.press, value: pressed)
    }
}

/// The grey tray that holds one row of keys, inset 2.
public struct NoirKeyTray<Content: View>: View {
    let spacing: CGFloat
    let content: Content
    public init(spacing: CGFloat = 2, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        HStack(spacing: spacing) { content }
            .padding(2)
            .noirKeyTrayBackground()
    }
}

// MARK: - Key hints

/// A shortcut cap: 16 high, semibold.
public struct NoirKeyHint: View {
    let key: String
    var filled: Bool
    var scale: CGFloat
    public init(_ key: String, filled: Bool = false, scale: CGFloat = 1) {
        self.key = key
        self.filled = filled
        self.scale = scale
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: Noir.radiusTag * scale, style: .continuous)
        Text(key)
            .font(Noir.label(max(11 * scale, 10), .semibold))
            .foregroundStyle(filled ? Noir.ink : Noir.ink2)
            .padding(.horizontal, key.count > 1 ? 4 * scale : 0)
            .frame(minWidth: 16 * scale, minHeight: 16 * scale)
            .background(shape.fill(filled ? Noir.keyRaised : .clear))
            .overlay(shape.strokeBorder(filled ? .clear : Noir.hairline, lineWidth: 1))
            .fixedSize()
            .accessibilityHidden(true)
    }
}

// MARK: - Switch

/// A 40×24 switch: green with the white knob at the right when on, grey when off.
public struct NoirSwitchStyle: ToggleStyle {
    var showsLabel: Bool
    public init(showsLabel: Bool = true) { self.showsLabel = showsLabel }

    public func makeBody(configuration: Configuration) -> some View {
        NoirSwitchBody(configuration: configuration, showsLabel: showsLabel)
    }
}

private struct NoirSwitchBody: View {
    let configuration: ToggleStyleConfiguration
    let showsLabel: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            if showsLabel {
                configuration.label
                Spacer(minLength: 8)
            }
            NoirSwitchGraphic(isOn: configuration.isOn)
                .noirFocusRing(Capsule(), isFocused: focused)
                .opacity(isEnabled ? 1 : 0.45)
                .contentShape(Capsule())
                .onTapGesture { if isEnabled { configuration.isOn.toggle() } }
                .focusable(isEnabled)
                .focused($focused)
                .focusEffectDisabled()
                .onKeyPress(.space) { configuration.isOn.toggle(); return .handled }
                .animation(Motion.adaptive(reduceMotion, Motion.quick), value: configuration.isOn)
        }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

/// The switch graphic on its own.
public struct NoirSwitchGraphic: View {
    let isOn: Bool
    let width: CGFloat
    let height: CGFloat
    @Environment(\.isFocused) private var isFocused

    public init(isOn: Bool, width: CGFloat = 40, height: CGFloat = 24) {
        self.isOn = isOn
        self.width = width
        self.height = height
    }

    public var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule().fill(isOn ? Noir.ok : Noir.keyPressed)
                .overlay(Capsule().strokeBorder(Noir.theme.increaseContrast ? Color.white.opacity(0.45) : .clear, lineWidth: 1))
            Circle().fill(Color.white)
                .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                .frame(width: height - 4, height: height - 4)
                .padding(2)
        }
        .frame(width: width, height: height)
        .noirFocusRing(Capsule(), isFocused: isFocused)
    }
}

/// The flat grey thumb of sliders and the volume control on a track.
public struct NoirThumb: View {
    public init() {}
    public var body: some View {
        Circle()
            .fill(Color(hex: 0x8E8E92))
            .overlay(Circle().strokeBorder(Color.white.opacity(Noir.theme.increaseContrast ? 0.6 : 0.12), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
    }
}

// MARK: - Track keys (M, S, R, input monitoring)

/// A track's M, S, R and input monitoring keys. Each kind has its own colour when it is on, the letter
/// turns bold and the fill changes, so the state never rests on hue alone.
public struct NoirTrackKey: View {
    public enum Kind: Sendable { case mute, solo, arm, monitor }
    let kind: Kind
    let label: LocalizedStringKey
    var width: CGFloat?
    var height: CGFloat
    @Binding var isOn: Bool
    @Environment(\.isFocused) private var isFocused
    @Environment(\.noirSurface) private var surface

    /// `width` nil fills the space offered.
    public init(_ kind: Kind, label: LocalizedStringKey, isOn: Binding<Bool>, width: CGFloat? = 30, height: CGFloat = 24) {
        self.kind = kind
        self.label = label
        self.width = width
        self.height = height
        _isOn = isOn
    }

    public var body: some View {
        Button { isOn.toggle() } label: {
            glyph
                .foregroundStyle(ink)
                .frame(width: width, height: height)
                .frame(maxWidth: width == nil ? .infinity : nil)
                .background(Noir.keyShape.fill(isOn ? fill : surface.keyFill))
                .overlay(Noir.keyShape.strokeBorder(Noir.theme.increaseContrast ? Color.white.opacity(0.3) : .clear, lineWidth: 1))
                .contentShape(Noir.keyShape)
        }
        .buttonStyle(NoirTrackKeyPressStyle())
        .help(Text(label))
        .accessibilityLabel(Text(label))
        .accessibilityValue(isOn ? Text("On") : Text("Off"))
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }

    @ViewBuilder private var glyph: some View {
        switch kind {
        case .mute: letter("M")
        case .solo: letter("S")
        case .arm: letter("R")
        case .monitor: Image(systemName: "headphones").font(.system(size: 11.5, weight: .medium))
        }
    }

    private func letter(_ s: String) -> some View { Text(verbatim: s).font(.system(size: 13, weight: isOn ? .bold : .regular)) }

    private var ink: Color {
        guard isOn else { return Noir.ink }
        return kind == .arm ? Noir.recordGlow : Noir.keyOnInk
    }

    private var fill: Color {
        switch kind {
        case .mute: Noir.mute
        case .monitor: Noir.keyOn
        case .solo: Noir.warn
        case .arm: Color(hex: 0x4A2422)
        }
    }
}

private struct NoirTrackKeyPressStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .noirFocusRing(Noir.keyShape, isFocused: isFocused)
    }
}

// MARK: - Knob

/// A flat grey knob in a dark ring, with a green arc from its resting position to its value. Drag up or
/// down (⌥ for fine), use the arrow keys, or double-click to reset. `inline` puts the label and value to its
/// right on one line.
public struct NoirKnob: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String
    var diameter: CGFloat
    var inline: Bool
    /// False when the value is shown elsewhere (the deck's MASTER caption).
    var showsValue = true
    var showsLabel: Bool
    var stackedLabel: Bool
    var defaultValue: Double?
    var format: (Double) -> String
    var parse: ((String) -> Double?)?
    @State private var dragStart: Double?
    @State private var typing = false
    @State private var typed = ""
    @FocusState private var focused: Bool

    public init(_ label: String, showsLabel: Bool = true, value: Binding<Double>, in range: ClosedRange<Double>, diameter: CGFloat = 24, inline: Bool = true, stackedLabel: Bool = false,
                defaultValue: Double? = nil, format: @escaping (Double) -> String = { String(format: "%.1f", $0) },
                parse: ((String) -> Double?)? = nil) {
        self.label = label
        self.showsLabel = showsLabel
        self.stackedLabel = stackedLabel
        _value = value
        self.range = range
        self.diameter = diameter
        self.inline = inline
        self.defaultValue = defaultValue
        self.format = format
        self.parse = parse
    }

    private var fraction: Double { (value - range.lowerBound) / max(range.upperBound - range.lowerBound, 1e-9) }

    public var body: some View {
        Group {
            if inline {
                HStack(spacing: 5) {
                    dial
                    if stackedLabel {
                        VStack(alignment: .leading, spacing: 1) {
                            if showsLabel { Text(label).noirCaption(10).fixedSize() }
                            valueLabel
                        }
                    } else {
                        if showsLabel { Text(label).noirCaption(10).fixedSize() }
                        if showsValue { valueLabel }
                    }
                }
            } else {
                VStack(spacing: 3) {
                    dial
                    Text(label).noirCaption(10)
                    Text(format(value)).font(Noir.label(10.5)).foregroundStyle(Noir.ink).monospacedDigit().lineLimit(1)
                }
            }
        }
        .popover(isPresented: $typing, arrowEdge: .bottom) {
            HStack(spacing: 8) {
                Text(label).noirCaption()
                TextField(label, text: $typed)
                    .frame(width: 90)
                    .onSubmit { commitTyped() }
            }
            .padding(12)
            .noirScreen()
            .onAppear { typed = format(value) }
            .onExitCommand { typing = false }
        }
        .accessibilityElement()
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(format(value)))
        .accessibilityAdjustableAction { dir in step(dir == .increment ? 1 : -1) }
    }

    private var valueLabel: some View {
        Text(format(value)).font(Noir.label(10.5)).foregroundStyle(Noir.ink).monospacedDigit().lineLimit(1).fixedSize()
    }

    private var dial: some View {
        ZStack {
            ring
            Circle()
                .fill(Noir.knob)
                .overlay(alignment: .top) {
                    Capsule().fill(Noir.ink).frame(width: max(diameter * 0.05, 1.5), height: diameter * 0.24).padding(.top, diameter * 0.03)
                }
                .rotationEffect(.degrees(-135 + 270 * fraction))
                .padding(max(diameter * 0.13, 3.5))
                .frame(width: diameter + 4, height: diameter + 4)
        }
        .frame(width: diameter + 4, height: diameter + 4)
        .contentShape(Circle())
        .noirFocusRing(Circle(), isFocused: focused)
        .gesture(DragGesture(minimumDistance: 1).onChanged { g in
            if dragStart == nil { dragStart = fraction }
            let fine = NSEvent.modifierFlags.contains(.option)
            let f = min(max((dragStart ?? 0) - Double(g.translation.height) / (fine ? 1500 : 150), 0), 1)
            value = range.lowerBound + f * (range.upperBound - range.lowerBound)
        }.onEnded { _ in
            dragStart = nil
            Self.returnFocusToWindow()
        })
        // Double-click or ⌥-click resets; typing a value is Return when focused, or the menu (T-28).
        .onTapGesture(count: 2) { reset() }
        .simultaneousGesture(TapGesture().modifiers(.option).onEnded { reset() })
        .onScrollWheel { _, dy, precise in
            let span = range.upperBound - range.lowerBound
            value = min(max(value + Double(dy) * span / (precise ? 600 : 60), range.lowerBound), range.upperBound)
        }
        .contextMenu {
            Button("Set Value…") { typing = true }
            if defaultValue != nil { Button("Reset") { reset() } }
        }
        // Knobs take the keyboard only through Full Keyboard Access; the lanes own it otherwise (T-18).
        .focusable(NSApp?.isFullKeyboardAccessEnabled ?? false)
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { step(1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.downArrow) { step(-1); return .handled }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.return) { typing = true; return .handled }
        .help(Text("\(label): drag up or down or scroll; double-click resets"))
    }

    private func reset() {
        if let d = defaultValue { value = d }
        Self.returnFocusToWindow()
    }

    /// After a knob is used, the keyboard goes back to the window's main view (the lanes).
    static func returnFocusToWindow() {
        guard let w = NSApp.keyWindow, let target = w.initialFirstResponder, !(w.firstResponder is NSText) else { return }
        w.makeFirstResponder(target)
    }

    private func commitTyped() {
        let cleaned = typed.replacingOccurrences(of: "−", with: "-").trimmingCharacters(in: .whitespaces)
        if let v = parse?(cleaned) ?? Double(cleaned.filter { "-+.0123456789".contains($0) }) {
            value = min(max(v, range.lowerBound), range.upperBound)
        }
        typing = false
    }

    private func step(_ dir: Double) {
        let span = (range.upperBound - range.lowerBound) / 100
        value = min(max(value + dir * span, range.lowerBound), range.upperBound)
    }

    /// The dark ring and the green arc. The arc grows from the reset value (the centre for pan).
    private var ring: some View {
        let w = max(diameter * 0.07, 2)
        let rest = defaultValue.map { ($0 - range.lowerBound) / max(range.upperBound - range.lowerBound, 1e-9) } ?? 0
        let from = min(rest, fraction), to = max(rest, fraction)
        return ZStack {
            Circle().inset(by: w / 2).trim(from: 0, to: 0.75).stroke(Noir.knobRing, style: StrokeStyle(lineWidth: w, lineCap: .round))
            if to - from > 0.004 {
                Circle().inset(by: w / 2).trim(from: from * 0.75, to: to * 0.75).stroke(Noir.ok, style: StrokeStyle(lineWidth: w, lineCap: .round))
            }
        }
        .rotationEffect(.degrees(135))
        .accessibilityHidden(true)
    }
}

// MARK: - Level bar

/// A thin level bar on a near-black slot: green, yellow from `hot`, red in the top two percent.
public struct NoirLevelBar: View {
    var level: Double
    var vertical: Bool
    var hot: Double
    public init(level: Double, vertical: Bool = true, hot: Double = 0.8) {
        self.level = level
        self.vertical = vertical
        self.hot = hot
    }

    public var body: some View {
        Canvas { ctx, size in
            func band(_ from: Double, _ to: Double) -> CGRect {
                vertical ? CGRect(x: 0, y: size.height * (1 - to), width: size.width, height: size.height * (to - from))
                    : CGRect(x: size.width * from, y: 0, width: size.width * (to - from), height: size.height)
            }
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Noir.meterUnlit))
            let v = min(max(level, 0), 1)
            ctx.fill(Path(band(0, min(v, hot))), with: .color(Noir.meterLit))
            if v > hot { ctx.fill(Path(band(hot, min(v, 0.98))), with: .color(Noir.meterHot)) }
            if v > 0.98 { ctx.fill(Path(band(0.98, v)), with: .color(Noir.record)) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 1.5))
        .accessibilityHidden(true)
    }
}
