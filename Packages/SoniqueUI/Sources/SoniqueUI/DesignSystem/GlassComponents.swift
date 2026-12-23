import SwiftUI

/// An icon key with a label and tooltip (headers, panels).
public struct GlassIconButton: View {
    let systemImage: String
    let label: LocalizedStringKey
    var isOn: Bool
    var size: CGFloat
    let action: () -> Void

    public init(_ label: LocalizedStringKey, systemImage: String, isOn: Bool = false, size: CGFloat = 28, action: @escaping () -> Void) {
        self.label = label
        self.systemImage = systemImage
        self.isOn = isOn
        self.size = size
        self.action = action
    }

    public var body: some View {
        Button(action: action) { Image(systemName: systemImage) }
            .buttonStyle(NoirIconKeyStyle(size: size, isOn: isOn))
            .help(Text(label))
            .accessibilityLabel(Text(label))
            .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }
}

/// A designed empty state (never a bare "No data"): one glyph, a title and one sentence.
public struct EmptyStateView: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let systemImage: String

    public init(_ title: LocalizedStringKey, message: LocalizedStringKey, systemImage: String) {
        self.title = title
        self.message = message
        self.systemImage = systemImage
    }

    public var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage).font(.system(size: 26, weight: .light)).foregroundStyle(Noir.ink2)
            Text(title).font(.headline).foregroundStyle(Noir.ink)
            Text(message).font(.body).foregroundStyle(Noir.ink2).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Monospaced digits for time read-outs.
extension View {
    public func timeReadout() -> some View {
        font(Noir.label(13))
    }
}
