import SwiftUI

// The transport keys: flat rounded rectangles in one tray. The colour says what is happening: green while
// playing, red while recording, gold while the loop is on, purple while the metronome is on.

/// One transport key. Clear in its tray until hovered; `isActive` fills it with its colour.
public struct NoirTransportKeyStyle: ButtonStyle {
    public enum Kind: Sendable { case standard, play, record, loop, metronome }
    var kind: Kind
    var isActive: Bool
    var width: CGFloat
    var height: CGFloat

    public init(_ kind: Kind = .standard, isActive: Bool = false, width: CGFloat = 38, height: CGFloat = 28) {
        self.kind = kind
        self.isActive = isActive
        self.width = width
        self.height = height
    }

    public func makeBody(configuration: Configuration) -> some View {
        NoirTransportKeyBody(configuration: configuration, style: self)
    }
}

private struct NoirTransportKeyBody: View {
    let configuration: ButtonStyleConfiguration
    let style: NoirTransportKeyStyle
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @State private var hover = false

    var body: some View {
        let pressed = configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: max(Noir.radiusKey, style.height * 0.16), style: .continuous)
        configuration.label
            .foregroundStyle(Noir.ink)
            .frame(width: style.width, height: style.height)
            .background(shape.fill(fill(pressed: pressed)))
            .overlay(shape.strokeBorder(Noir.theme.increaseContrast ? Color.white.opacity(0.3) : .clear, lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(shape)
            .noirFocusRing(shape, isFocused: isFocused)
            .onHover { hover = $0 && isEnabled }
            .animation(Motion.press, value: pressed)
            .animation(Motion.press, value: style.isActive)
    }

    private func fill(pressed: Bool) -> Color {
        if style.isActive {
            switch style.kind {
            case .standard: return Noir.keyRaised
            case .play: return pressed ? Noir.playPressed : Noir.play
            case .record: return pressed ? Noir.record.opacity(0.8) : Noir.record
            case .loop: return pressed ? Noir.loop.opacity(0.8) : Noir.loop
            case .metronome: return pressed ? Noir.countIn.opacity(0.8) : Noir.countIn
            }
        }
        if pressed { return Noir.keyPressed }
        return hover ? Color.white.opacity(0.07) : .clear
    }
}

/// Stop: a white square.
struct StopGlyph: View {
    let size: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.12, style: .continuous).fill(Noir.ink).frame(width: size, height: size)
    }
}

/// Record: a red dot, white on the red key while recording.
struct RecordGlyph: View {
    let size: CGFloat
    let active: Bool
    var body: some View {
        Circle().fill(active ? Color.white : Noir.record).frame(width: size, height: size)
    }
}

/// Play or pause.
struct PlayPauseGlyph: View {
    let playing: Bool
    let size: CGFloat
    var body: some View {
        Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: size, weight: .regular))
    }
}
