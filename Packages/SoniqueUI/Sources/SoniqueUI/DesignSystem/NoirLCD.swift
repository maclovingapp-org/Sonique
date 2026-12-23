import SwiftUI

/// The dark display: the transport's time read-out, loudness and the effect graphs. A flat near-black panel
/// with pale blue type.
public struct NoirLCD<Content: View>: View {
    let radius: CGFloat
    let padding: EdgeInsets
    let content: Content

    public init(radius: CGFloat = Noir.radiusCard, padding: EdgeInsets = EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12),
                @ViewBuilder content: () -> Content) {
        self.radius = radius
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .foregroundStyle(Noir.lcdInk)
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(shape.fill(Noir.lcd))
            .overlay(shape.strokeBorder(Noir.theme.increaseContrast ? Noir.hairline : .clear, lineWidth: 1))
    }
}

/// A time on the display: the hours, minutes and seconds that are still zero are dimmed, so the part that
/// counts stands out.
struct LCDTime: View {
    let text: String
    let size: CGFloat

    var body: some View {
        let lead = Self.leadingZeros(text)
        Text("\(Text(text.prefix(lead)).foregroundStyle(Noir.lcdGhost))\(Text(text.dropFirst(lead)))")
            .font(Noir.label(size, .regular))
            .lineLimit(1)
    }

    /// How many leading characters are zeros and their separators ("00:00:07.450" → 7). At least one digit
    /// before the decimal point always stays lit.
    /// How many characters to dim. A unit letter ("00 h 00 m") ends the run.
    static func leadingZeros(_ text: String) -> Int {
        let whole = text.firstIndex(of: ".") ?? text.endIndex
        var n = 0
        for c in text[..<whole] {
            guard c == "0" || c == ":" || c == " " else { break }
            n += 1
        }
        // Everything before the point is zero: keep its last digit.
        if n > 0, n == text.distance(from: text.startIndex, to: whole) { n -= 1 }
        return n
    }
}
