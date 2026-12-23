import SoniqueAudio
import SoniqueCore
import SwiftUI

/// The loudness read-out's content, shown in the Loudness panel.
struct LoudnessReadoutView: View {
    let readout: LoudnessReadout
    let target: Double
    let s: CGFloat

    private func font(_ u: CGFloat) -> CGFloat { max(u * s, 10) }
    static func measured(_ v: Double) -> Bool { v.isFinite && v > -70 }
    static func num(_ v: Double) -> String { measured(v) ? String(format: "%.1f", v).replacingOccurrences(of: "-", with: "−") : "–" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Loudness").font(Noir.label(font(11))).foregroundStyle(Noir.lcdDim)
                Spacer(minLength: 4)
                Text(String(format: "%.0f", target).replacingOccurrences(of: "-", with: "−"))
                    .font(Noir.label(font(11))).foregroundStyle(Noir.lcdDim)
                    .help("Target loudness (LUFS)")
            }
            Spacer(minLength: 2)
            if Self.measured(readout.integrated) {
                HStack(alignment: .lastTextBaseline, spacing: 6 * s) {
                    Text(Self.num(readout.integrated)).font(.system(size: max(30 * s, 18)).monospacedDigit())
                        .shadow(color: .white.opacity(0.3), radius: 5 * s)
                    Text("LUFS").font(Noir.label(font(11))).foregroundStyle(Noir.lcdDim)
                }
                .lineLimit(1)
            } else {
                HStack(alignment: .lastTextBaseline, spacing: 8 * s) {
                    Text("–").font(.system(size: max(30 * s, 18))).foregroundStyle(Noir.lcdDim)
                    Text("Play to measure").font(Noir.label(font(11))).foregroundStyle(Noir.lcdDim).lineLimit(1)
                }
            }
            Spacer(minLength: 2)
            HStack(spacing: 6) {
                Text("S \(Self.num(readout.shortTerm))  M \(Self.num(readout.momentary))  TP \(Self.num(readout.truePeakDB))")
                    .font(Noir.label(font(10.5))).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 2)
                if Self.measured(readout.integrated) { status }
            }
        }
    }

    private var status: some View {
        let delta = readout.integrated - target
        let onTarget = abs(delta) <= 1
        return HStack(spacing: 3) {
            Image(systemName: onTarget ? "checkmark" : (delta > 0 ? "arrow.down" : "arrow.up")).font(.system(size: font(9), weight: .bold))
            Text(onTarget ? "On target" : String(format: "%+.1f LU", delta).replacingOccurrences(of: "-", with: "−"))
                .font(Noir.label(font(10)))
        }
        .foregroundStyle(onTarget ? Noir.lcdInk : Noir.warn)
        .padding(.horizontal, 5 * s)
        .padding(.vertical, 2)
        .background(Noir.tagShape.fill(Color.white.opacity(0.08)))
        .fixedSize()
    }

    static func spoken(_ r: LoudnessReadout, target: Double) -> String {
        guard measured(r.integrated) else { return "Not measured yet. Play to measure." }
        let delta = r.integrated - target
        let verdict = abs(delta) <= 1 ? "on target" : String(format: "%.1f LU %@ target", abs(delta), delta > 0 ? "above" : "below")
        return String(format: "%.1f LUFS integrated, %@", r.integrated, verdict)
    }
}
