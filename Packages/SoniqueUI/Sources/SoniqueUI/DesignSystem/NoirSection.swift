import SwiftUI

/// A group of rows: a caption over a card of rows at least 36 high, separated by `line`.
/// A row is an SF label at the left and its control at the right. Replaces the grouped `Form`.
public struct NoirSection<Content: View>: View {
    let title: LocalizedStringKey?
    let footer: LocalizedStringKey?
    let content: Content

    public init(_ title: LocalizedStringKey? = nil, footer: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title).noirCaption(12, weight: .semibold).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            }
            Group(subviews: content) { rows in
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                        if i > 0 { Rectangle().fill(Noir.line).frame(height: 1).padding(.leading, 12) }
                        row
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    }
                }
                .noirCard()
            }
            .labeledContentStyle(NoirLabeledContentStyle())
            if let footer {
                Text(footer).font(Noir.detailFont).foregroundStyle(Noir.ink2).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            }
        }
    }
}

/// A row: an SF label (with an optional detail line) at the left, the control at the right.
public struct NoirRow<Control: View>: View {
    let label: Text
    let detail: Text?
    let control: Control

    public init(_ label: LocalizedStringKey, detail: LocalizedStringKey? = nil, @ViewBuilder control: () -> Control) {
        self.label = Text(label)
        self.detail = detail.map { Text($0) }
        self.control = control()
    }

    /// A localized label with a computed detail line.
    public init(_ label: LocalizedStringKey, detailText: String?, @ViewBuilder control: () -> Control) {
        self.label = Text(label)
        self.detail = detailText.map { Text(verbatim: $0) }
        self.control = control()
    }

    public init(verbatim label: String, detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.label = Text(verbatim: label)
        self.detail = detail.map { Text(verbatim: $0) }
        self.control = control()
    }

    public var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                label.font(.body).foregroundStyle(Noir.ink)
                if let detail { detail.font(Noir.detailFont).foregroundStyle(Noir.ink2).fixedSize(horizontal: false, vertical: true) }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            control
        }
        .accessibilityElement(children: .contain)
    }
}

/// `LabeledContent` inside Noir sections: label at the left, content at the right.
public struct NoirLabeledContentStyle: LabeledContentStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.font(.body).foregroundStyle(Noir.ink).layoutPriority(1)
            Spacer(minLength: 8)
            configuration.content
        }
    }
}

/// A note line inside a section (SF 11, secondary ink).
public struct NoirNote: View {
    let text: Text
    public init(_ text: LocalizedStringKey) { self.text = Text(text) }
    public init(verbatim text: String) { self.text = Text(verbatim: text) }
    public var body: some View {
        text.font(Noir.detailFont).foregroundStyle(Noir.ink2).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Lets a scroll view take the height of its content, but never more than `max`.
public struct ScrollHeightCap: Layout {
    public let max: CGFloat
    public init(max: CGFloat) { self.max = max }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let s = subviews.first else { return .zero }
        let ideal = s.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: Swift.min(ideal.height, max, proposal.height ?? .infinity))
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// A designed empty state: one glyph, one sentence and at most one action.
public struct NoirEmptyState<Action: View>: View {
    let systemImage: String
    let message: LocalizedStringKey
    let action: Action

    public init(_ message: LocalizedStringKey, systemImage: String, @ViewBuilder action: () -> Action) {
        self.message = message
        self.systemImage = systemImage
        self.action = action()
    }

    public var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage).font(.system(size: 26, weight: .light)).foregroundStyle(Noir.ink2)
            Text(message).font(.body).foregroundStyle(Noir.ink2).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            action
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension NoirEmptyState where Action == EmptyView {
    public init(_ message: LocalizedStringKey, systemImage: String) {
        self.init(message, systemImage: systemImage) { EmptyView() }
    }
}

/// A separator between menu items (menus are native; this is the only place a system divider is used).
public struct NoirMenuSeparator: View {
    public init() {}
    public var body: some View { Divider() }
}

/// A small progress ring: determinate with a fraction, a turning arc without one.
public struct NoirProgressRing: View {
    let fraction: Double?
    var size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public init(fraction: Double?, size: CGFloat = 18) {
        self.fraction = fraction
        self.size = size
    }

    public var body: some View {
        ZStack {
            Circle().stroke(Noir.hairline, lineWidth: 2.5)
            if let fraction {
                Circle().trim(from: 0, to: CGFloat(min(max(fraction, 0), 1)))
                    .stroke(Noir.ok, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else {
                TimelineView(.animation(paused: reduceMotion)) { ctx in
                    let a = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
                    Circle().trim(from: 0, to: 0.3)
                        .stroke(Noir.ok, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(a))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue(fraction.map { Text("\(Int($0 * 100)) percent") } ?? Text("Working"))
    }
}
