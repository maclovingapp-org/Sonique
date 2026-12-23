import SwiftUI

/// A volume control with the level inside it: a dark capsule, a green bar per channel and a grey knob over
/// them. Drag the knob (⌥ for fine), scroll, use the arrow keys, or double-click for 0 dB.
struct VolumeSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = VerticalFader.range
    let label: String
    var isActive = false
    /// False hides the level bars (Settings ▸ Show track meters).
    var showsLevel = true
    /// The mixer's faders also move to a click on their track.
    var jumpsToClick = false
    var read: @MainActor () -> MeterLevels = { .silent }
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.noirSurface) private var surface
    @State private var dragStart: Double?
    @FocusState private var focused: Bool

    /// The tracks' fader law for the usual range, otherwise linear in dB.
    static func fraction(_ db: Double, in r: ClosedRange<Double>) -> Double {
        r == VerticalFader.range ? VerticalFader.fraction(db) : min(max((db - r.lowerBound) / (r.upperBound - r.lowerBound), 0), 1)
    }

    static func db(_ f: Double, in r: ClosedRange<Double>) -> Double {
        r == VerticalFader.range ? VerticalFader.db(f) : r.lowerBound + min(max(f, 0), 1) * (r.upperBound - r.lowerBound)
    }

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height, knob = min(h, 24)
            let travel = max(geo.size.width - knob, 1)
            let x = travel * Self.fraction(value, in: range)
            ZStack(alignment: .leading) {
                Capsule().fill(surface.keyFill)
                    .overlay(Capsule().strokeBorder(Noir.theme.increaseContrast ? Noir.hairline : .clear, lineWidth: 1))
                if showsLevel {
                    level.padding(.horizontal, knob * 0.35).frame(height: 10)
                }
                Circle()
                    .fill(Color(hex: 0x8E9092).opacity(0.86))
                    .overlay(Circle().strokeBorder(Color.white.opacity(Noir.theme.increaseContrast ? 0.7 : 0.10), lineWidth: 1))
                    .frame(width: knob, height: knob)
                    .offset(x: x)
            }
            .frame(width: geo.size.width, height: h)
            .contentShape(Capsule())
            .noirFocusRing(Capsule(), isFocused: focused)
            .gesture(DragGesture(minimumDistance: jumpsToClick ? 0 : 1).onChanged { g in
                // Relative to where the knob was, so a click that misses it never jumps a track's volume.
                if dragStart == nil {
                    let onKnob = abs(g.startLocation.x - (x + knob / 2)) <= knob / 2
                    dragStart = jumpsToClick && !onKnob ? Double((g.startLocation.x - knob / 2) / travel) : Self.fraction(value, in: range)
                }
                let fine = NSEvent.modifierFlags.contains(.option) ? 0.2 : 1
                value = Self.db((dragStart ?? 0) + Double(g.translation.width / travel) * fine, in: range)
            }.onEnded { _ in dragStart = nil })
            .simultaneousGesture(TapGesture(count: 2).onEnded { value = 0 })
        }
        .opacity(isEnabled ? 1 : 0.45)
        .onScrollWheel { _, dy, precise in if isEnabled { nudge(Double(dy) * (precise ? 0.05 : 0.5)) } }
        .focusable(isEnabled)
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.rightArrow) { nudge(0.5); return .handled }
        .onKeyPress(.upArrow) { nudge(0.5); return .handled }
        .onKeyPress(.leftArrow) { nudge(-0.5); return .handled }
        .onKeyPress(.downArrow) { nudge(-0.5); return .handled }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(TransportZone.db(value))
        .accessibilityAdjustableAction { dir in nudge(dir == .increment ? 1 : -1) }
    }

    @ViewBuilder private var level: some View {
        if isActive {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in LevelBars(levels: read()) }
        } else {
            LevelBars(levels: read())
        }
    }

    private func nudge(_ d: Double) { value = min(max(value + d, range.lowerBound), range.upperBound) }
}

/// One thin horizontal bar per channel: green, yellow from −12 dB, red near full scale, with a peak-hold tick.
struct LevelBars: View {
    let levels: MeterLevels

    var body: some View {
        Canvas { g, size in
            let n = min(max(levels.peak.count, 1), 2)
            let gap: CGFloat = 2, h = min((size.height - gap * CGFloat(n - 1)) / CGFloat(n), 4)
            let top = (size.height - h * CGFloat(n) - gap * CGFloat(n - 1)) / 2
            for ch in 0..<n {
                let y = top + CGFloat(ch) * (h + gap)
                let peak = ch < levels.peak.count ? MeterCanvas.position(levels.peak[ch]) : 0
                let hold = ch < levels.hold.count ? MeterCanvas.position(levels.hold[ch]) : 0
                if peak > 0 {
                    g.fill(Path(CGRect(x: 0, y: y, width: size.width * peak, height: h)),
                           with: .linearGradient(MeterCanvas.gradient, startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
                }
                if hold > 0.01 {
                    g.fill(Path(CGRect(x: size.width * hold - 2, y: y, width: 2, height: h)), with: .color(MeterCanvas.color(at: hold)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
