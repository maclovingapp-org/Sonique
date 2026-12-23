import SoniqueCore
import SwiftUI

/// The one "has effects" key (P-14): "FX", or "FX 2" with the count, on a track header, a mixer channel
/// and the mixer's master. It shows that chain in Track Effects and never changes the selection (P-15).
/// A chain that is turned off reads "FX Off".
struct FXBadge: View {
    @Bindable var model: DocumentModel
    let target: RackTarget
    /// Fills the width offered (the mixer's strips).
    var expands = false
    @Environment(\.noirSurface) private var surface

    private var count: Int { model.rackEffects(target).count }
    private var bypassed: Bool { count > 0 && model.rackIsBypassed(target) }
    private var name: String { model.rackTargetName(target) }

    static func text(count: Int, bypassed: Bool) -> String {
        count == 0 ? "FX" : (bypassed ? "FX Off" : "FX \(count)")
    }

    var body: some View {
        Button { model.showTrackEffects(target) } label: {
            Text(Self.text(count: count, bypassed: bypassed))
                .font(.system(size: 12, weight: count == 0 || bypassed ? .regular : .semibold))
                .fixedSize()
                .foregroundStyle(bypassed ? Noir.ink2 : (count == 0 ? Noir.ink : Noir.ok))
                .padding(.horizontal, 6)
                .frame(minWidth: 30, maxWidth: expands ? .infinity : nil)
                .frame(height: 24)
                .background(Noir.keyShape.fill(surface.keyFill))
                .contentShape(Noir.keyShape)
        }
        .buttonStyle(.plain)
        .help(count == 0 ? "Add effects to \(name)" : "\(count) effects on \(name)\(bypassed ? ", turned off" : "")")
        .accessibilityLabel("Track Effects for \(name)")
        .accessibilityValue(count == 0 ? "None" : "\(count)\(bypassed ? ", off" : "")")
    }
}
