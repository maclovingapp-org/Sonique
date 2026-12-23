import SwiftUI

/// A compact peak/RMS meter with peak-hold and a sticky clip light. Draws with Canvas and
/// only animates (TimelineView) while `isActive`, so idle CPU stays at zero.
public struct LevelMeterView: View {
    let read: @MainActor () -> MeterLevels
    let isActive: Bool
    var vertical: Bool = true
    var style: Preferences.MeterStyle = .gradient
    var onResetClip: (() -> Void)?
    var label: String

    public init(isActive: Bool, vertical: Bool = true, style: Preferences.MeterStyle = .gradient, label: String = "Level meter",
                read: @escaping @MainActor () -> MeterLevels, onResetClip: (() -> Void)? = nil) {
        self.label = label
        self.read = read
        self.isActive = isActive
        self.vertical = vertical
        self.style = style
        self.onResetClip = onResetClip
    }

    public var body: some View {
        Group {
            if isActive {
                TimelineView(.animation(minimumInterval: 1.0 / 60)) { _ in
                    accessibleMeter(read())
                }
            } else {
                accessibleMeter(read())
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onResetClip?() }
    }

    private func accessibleMeter(_ levels: MeterLevels) -> some View {
        MeterCanvas(levels: levels, vertical: vertical, style: style)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(Text(MeterCanvas.describe(levels)))
            .accessibilityActions {
                if let onResetClip { Button("Clear Clip Light", action: onResetClip) }
            }
    }
}

struct MeterCanvas: View {
    let levels: MeterLevels
    let vertical: Bool
    let style: Preferences.MeterStyle
    static let floorDB: Float = -60

    static func position(_ linear: Float) -> CGFloat {
        guard linear > 0 else { return 0 }
        let db = 20 * log10(linear)
        return CGFloat(max(0, min(1, (db - floorDB) / -floorDB)))
    }

    /// Green, then yellow from about −12 dB, then red near full scale.
    static let gradient = Gradient(stops: [
        .init(color: Noir.meterLit, location: 0), .init(color: Noir.meterLit, location: 0.78),
        .init(color: Noir.meterHot, location: 0.84), .init(color: Noir.meterHot, location: 0.94), .init(color: Noir.record, location: 0.98),
    ])
    /// The colour the gradient has at `f` (0…1 over −60…0 dB).
    static func color(at f: CGFloat) -> Color { f > 0.97 ? Noir.record : (f > 0.8 ? Noir.meterHot : Noir.meterLit) }

    static func describe(_ l: MeterLevels) -> String {
        guard let p = l.peak.max(), p > 0 else { return "Silent" }
        return String(format: "%.1f dB peak%@", 20 * log10(p), l.clipped ? ", clipped" : "")
    }

    var body: some View {
        Canvas { ctx, size in
            let n = max(levels.peak.count, 1)
            let gap: CGFloat = 2
            let clipH: CGFloat = 4
            for ch in 0..<n {
                let peak = ch < levels.peak.count ? MeterCanvas.position(levels.peak[ch]) : 0
                let rms = ch < levels.rms.count ? MeterCanvas.position(levels.rms[ch]) : 0
                let hold = ch < levels.hold.count ? MeterCanvas.position(levels.hold[ch]) : 0
                let track: CGRect
                if vertical {
                    let w = (size.width - gap * CGFloat(n - 1)) / CGFloat(n)
                    track = CGRect(x: CGFloat(ch) * (w + gap), y: clipH + 1, width: w, height: size.height - clipH - 1)
                } else {
                    let h = (size.height - gap * CGFloat(n - 1)) / CGFloat(n)
                    track = CGRect(x: 0, y: CGFloat(ch) * (h + gap), width: size.width - clipH - 1, height: h)
                }
                ctx.fill(Path(track), with: .color(Noir.meterUnlit))
                func bar(_ f: CGFloat) -> CGRect {
                    vertical ? CGRect(x: track.minX, y: track.maxY - track.height * f, width: track.width, height: track.height * f)
                        : CGRect(x: track.minX, y: track.minY, width: track.width * f, height: track.height)
                }
                let gradient = Self.gradient
                let shading: GraphicsContext.Shading = vertical
                    ? .linearGradient(gradient, startPoint: CGPoint(x: 0, y: track.maxY), endPoint: CGPoint(x: 0, y: track.minY))
                    : .linearGradient(gradient, startPoint: CGPoint(x: track.minX, y: 0), endPoint: CGPoint(x: track.maxX, y: 0))
                switch style {
                case .gradient:
                    ctx.fill(Path(bar(peak)), with: shading)
                    ctx.fill(Path(bar(rms)), with: .color(.white.opacity(0.2)))
                case .rms:
                    ctx.fill(Path(bar(peak)), with: .color(Noir.meterLit.opacity(0.45)))
                    ctx.fill(Path(bar(rms)), with: .color(Noir.meterLit))
                case .bars:
                    let segments = 24
                    for s in 0..<segments {
                        let f0 = CGFloat(s) / CGFloat(segments), f1 = CGFloat(s + 1) / CGFloat(segments)
                        guard f0 < peak else { break }
                        let r0 = bar(f1), r1 = bar(f0)
                        let seg = vertical ? CGRect(x: r0.minX, y: r0.minY, width: r0.width, height: r0.height - r1.height - 1)
                            : CGRect(x: r1.maxX, y: r0.minY, width: r0.width - r1.width - 1, height: r0.height)
                        let color = Self.color(at: f0)
                        ctx.fill(Path(seg), with: .color(color))
                    }
                }
                if hold > 0 {
                    let hr = vertical ? CGRect(x: track.minX, y: track.maxY - track.height * hold, width: track.width, height: 1.5)
                        : CGRect(x: track.minX + track.width * hold - 1.5, y: track.minY, width: 1.5, height: track.height)
                    ctx.fill(Path(hr), with: .color(Self.color(at: hold)))
                }
            }
            let clip = vertical ? CGRect(x: 0, y: 0, width: size.width, height: clipH) : CGRect(x: size.width - clipH, y: 0, width: clipH, height: size.height)
            ctx.fill(Path(clip), with: .color(levels.clipped ? Noir.record : Noir.meterUnlit))
        }
    }
}
