import SoniqueDSP
import SwiftUI

/// Live effect graph (EQ curves, transfer curves, decay envelopes) drawn with Canvas.
struct ResponseGraphView: View {
    let curve: ResponseCurve

    private func xPos(_ x: Double, width: CGFloat) -> CGFloat {
        let r = curve.xRange
        if curve.logX {
            let lo = log10(max(r.lowerBound, 1e-6)), hi = log10(max(r.upperBound, r.lowerBound * 10))
            return CGFloat((log10(max(x, 1e-6)) - lo) / (hi - lo)) * width
        }
        return CGFloat((x - r.lowerBound) / max(r.upperBound - r.lowerBound, 1e-12)) * width
    }

    private func yPos(_ y: Double, height: CGFloat) -> CGFloat {
        let r = curve.yRange
        let f = (min(max(y, r.lowerBound), r.upperBound) - r.lowerBound) / max(r.upperBound - r.lowerBound, 1e-12)
        return height * CGFloat(1 - f)
    }

    var body: some View {
        Canvas { ctx, size in
            // Grid.
            let grid = gridValuesX()
            for gx in grid {
                let x = xPos(gx, width: size.width)
                ctx.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(.white.opacity(0.07)))
                ctx.draw(Text(label(gx)).font(Noir.label(9.5)).foregroundStyle(Noir.lcdDim), at: CGPoint(x: x + 2, y: size.height - 7), anchor: .leading)
            }
            for gy in gridValuesY() {
                let y = yPos(gy, height: size.height)
                ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.white.opacity(gy == 0 ? 0.2 : 0.07)))
                ctx.draw(Text(String(format: "%g", gy)).font(Noir.label(9.5)).foregroundStyle(Noir.lcdDim), at: CGPoint(x: 3, y: y - 6), anchor: .leading)
            }
            guard let first = curve.points.first else { return }
            var path = Path()
            path.move(to: CGPoint(x: xPos(first.x, width: size.width), y: yPos(first.y, height: size.height)))
            for p in curve.points.dropFirst() { path.addLine(to: CGPoint(x: xPos(p.x, width: size.width), y: yPos(p.y, height: size.height))) }
            var fill = path
            fill.addLine(to: CGPoint(x: xPos(curve.points.last?.x ?? first.x, width: size.width), y: size.height))
            fill.addLine(to: CGPoint(x: xPos(first.x, width: size.width), y: size.height))
            fill.closeSubpath()
            ctx.fill(fill, with: .linearGradient(Gradient(colors: [Color.white.opacity(0.14), Color.white.opacity(0)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            var glow = ctx
            glow.addFilter(.blur(radius: 3))
            glow.stroke(path, with: .color(.white.opacity(0.5)), style: StrokeStyle(lineWidth: 3, lineJoin: .round))
            ctx.stroke(path, with: .color(Noir.lcdInk), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
        }
        .padding(4)
        .overlay(alignment: .topTrailing) {
            Text("\(curve.yLabel)").font(Noir.label(10)).foregroundStyle(Noir.lcdDim).padding(6)
        }
        .background { NoirLCD(padding: EdgeInsets()) { Color.clear } }
        .accessibilityElement()
        .accessibilityLabel("Response graph")
        .accessibilityValue(curve.xLabel.isEmpty ? "" : "\(curve.xLabel) versus \(curve.yLabel)")
    }

    private func gridValuesX() -> [Double] {
        let r = curve.xRange
        if curve.logX {
            return [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000].filter { r.contains($0) }
        }
        let step = niceStep((r.upperBound - r.lowerBound) / 5)
        return stride(from: (r.lowerBound / step).rounded(.up) * step, through: r.upperBound, by: step).map { $0 }
    }

    private func gridValuesY() -> [Double] {
        let r = curve.yRange
        let step = niceStep((r.upperBound - r.lowerBound) / 4)
        return stride(from: (r.lowerBound / step).rounded(.up) * step, through: r.upperBound, by: step).map { $0 }
    }

    private func niceStep(_ raw: Double) -> Double {
        guard raw > 0 else { return 1 }
        let p = pow(10, floor(log10(raw)))
        for m in [1.0, 2, 2.5, 5, 10] where m * p >= raw { return m * p }
        return 10 * p
    }

    private func label(_ x: Double) -> String {
        if curve.logX { return x >= 1000 ? "\(Int(x / 1000))k" : "\(Int(x))" }
        return String(format: "%g", x)
    }
}
