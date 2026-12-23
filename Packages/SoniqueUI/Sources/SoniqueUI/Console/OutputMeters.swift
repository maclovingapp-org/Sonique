import SwiftUI

/// Live output meters: a green bar for each channel under a clip light. Click the light to clear it.
struct OutputMeters: View {
    @Bindable var model: DocumentModel
    let m: ConsoleMetrics
    let size: CGSize

    var body: some View {
        let active = model.meterSource?.isActive ?? false
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !active)) { _ in
            let lv = active ? (model.meterSource?.playbackLevels ?? .silent) : .silent
            content(lv)
        }
        .frame(width: size.width, height: size.height)
        .accessibilityElement()
        .accessibilityLabel("Output level")
        .accessibilityValue(Text(spoken))
    }

    private var spoken: String {
        let lv = model.meterSource?.playbackLevels ?? .silent
        let peak = lv.peak.max() ?? 0
        let db = 20 * log10(max(Double(peak), 1e-6))
        return (lv.clipped ? "Clipping. " : "") + (db < -60 ? "Silent" : String(format: "Peak %.0f dB", db))
    }

    /// Two bars (L, R) with a clip light on top that clears on click (§1.2).
    private func content(_ lv: MeterLevels) -> some View {
        let s = m.s
        let light = 6 * s
        return VStack(spacing: 3 * s) {
            Button { model.meterSource?.resetClip(track: nil) } label: {
                Circle().fill(lv.clipped ? Noir.record : Noir.meterUnlit).frame(width: light, height: light)
                    .frame(width: 24, height: max(light, 8)).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(lv.clipped ? "The output clipped. Click to clear." : "Clip light")
            .accessibilityLabel(lv.clipped ? "Clear clip light" : "Clip light, off")
            HStack(spacing: 3 * s) {
                bar(lv, 0).frame(width: 5 * s)
                bar(lv, 1).frame(width: 5 * s)
            }
            .frame(height: max(size.height - light - 3 * s, 10))
        }
    }

    private func bar(_ lv: MeterLevels, _ ch: Int) -> some View {
        let peak = ch < lv.peak.count ? lv.peak[ch] : (lv.peak.first ?? 0)
        let db = 20 * log10(max(Double(peak), 1e-6))
        return NoirLevelBar(level: min(max((db + 60) / 60, 0), 1), vertical: true)
    }
}
