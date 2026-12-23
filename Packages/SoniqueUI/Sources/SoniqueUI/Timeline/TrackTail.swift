import AppKit
import SoniqueCore
import SwiftUI

/// Under the last track: the lane grid continuing faintly so the area still reads as timeline. It is also a
/// drop target for audio files, which shows itself only while files are dragged over it: a ghost track and a
/// line in the status line (T-32, T-52, T-59).
struct TrackTailView: View {
    @Bindable var model: DocumentModel
    @State private var targeted = false

    var body: some View {
        let header = CGFloat(model.timeline.headerColumnWidth)
        ZStack(alignment: .topLeading) {
            SpareGrid(model: model)
                .padding(.leading, header)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if targeted {
                RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous)
                    .strokeBorder(Noir.ink.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .background(RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous).fill(Color.white.opacity(0.05)))
                    .overlay(Text("New track").noirCaption(10.5, color: Noir.ink))
                    .frame(height: max(TrackLayout.addRowHeight - 8, 40))
                    .padding(.leading, header + 4)
                    .padding(.trailing, 8)
                    .padding(.top, 4)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            model.importFiles(urls, at: 0, intoSelectedTrack: false)
            return true
        } isTargeted: { on in
            targeted = on
            model.hints.setHover("Drop to add the audio as a new track at 0:00", active: on)
        }
        .accessibilityHidden(true)
    }
}

/// The ruler's grid lines at 3%, below the tracks.
private struct SpareGrid: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let tl = model.timeline
        Canvas { g, size in
            let range = TimeRange(tl.scrollTime, tl.scrollTime + Double(size.width) / tl.pointsPerSecond)
            for tick in TimelineGrid.ticks(range: range, pps: tl.pointsPerSecond, format: tl.timeFormat, context: model.timeContext) where tick.level == 0 {
                let x = (tick.time - tl.scrollTime) * tl.pointsPerSecond
                g.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(Color.white.opacity(0.03)))
            }
        }
    }
}

/// A thin overlay scroller: a white 25% capsule, no track.
final class NoirScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let r = rect(for: .knob).insetBy(dx: 3, dy: 3)
        guard r.width > 0, r.height > 0 else { return }
        let w = min(r.width, r.height)
        let path = NSBezierPath(roundedRect: r, xRadius: w / 2, yRadius: w / 2)
        NSColor.white.withAlphaComponent(0.25).setFill()
        path.fill()
    }
}
