import AppKit
import SwiftUI

// Form controls: replacements for the system pop-up, segmented picker, stepper, slider,
// checkbox, disclosure group, search field and list, so Settings, sheets and panels carry no default
// macOS chrome. They keep native behaviour: real menus with checkmarks, keyboard focus, arrow keys,
// VoiceOver labels, values and adjustable actions. Every control uses the key shape.

// MARK: - Pop-up

/// A labelled pop-up row (`Picker` replacement): the label at the left, the pop-up at the right.
public struct NoirPicker<Selection: Hashable, Content: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Selection
    let isOptionEnabled: (Selection) -> Bool
    let content: Content

    public init(_ title: LocalizedStringKey, selection: Binding<Selection>, isOptionEnabled: @escaping (Selection) -> Bool = { _ in true }, @ViewBuilder content: () -> Content) {
        self.title = title
        _selection = selection
        self.isOptionEnabled = isOptionEnabled
        self.content = content()
    }

    public init<S: StringProtocol>(_ title: S, selection: Binding<Selection>, isOptionEnabled: @escaping (Selection) -> Bool = { _ in true }, @ViewBuilder content: () -> Content) {
        self.title = LocalizedStringKey(String(title))
        _selection = selection
        self.isOptionEnabled = isOptionEnabled
        self.content = content()
    }

    public var body: some View {
        NoirRow(title) {
            NoirPopup(title, selection: $selection, isOptionEnabled: isOptionEnabled) { content }
        }
    }
}

/// The pop-up itself: a 28-high key, at most `maxWidth` wide, truncating its value in the middle.
public struct NoirPopup<Selection: Hashable, Content: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Selection
    let maxWidth: CGFloat
    let isOptionEnabled: (Selection) -> Bool
    let content: Content
    @State private var hover = false
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled

    public init(_ title: LocalizedStringKey, selection: Binding<Selection>, maxWidth: CGFloat = 240, isOptionEnabled: @escaping (Selection) -> Bool = { _ in true }, @ViewBuilder content: () -> Content) {
        self.title = title
        _selection = selection
        self.maxWidth = maxWidth
        self.isOptionEnabled = isOptionEnabled
        self.content = content()
    }

    public var body: some View {
        Group(subviews: content) { subviews in
            let current = subviews.first { $0.containerValues.tag(for: Selection.self) == selection }
            Menu {
                ForEach(subviews) { option in
                    let tag = option.containerValues.tag(for: Selection.self)
                    Button {
                        if let tag { selection = tag }
                    } label: {
                        HStack {
                            option
                            if tag == selection { Image(systemName: "checkmark") }
                        }
                    }
                    .disabled(tag.map { !isOptionEnabled($0) } ?? true)
                }
            } label: {
                HStack(spacing: 6) {
                    Group { if let current { current } else { Text("Choose") } }
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Noir.ink2)
                }
                .font(.body)
                .foregroundStyle(Noir.ink)
                .padding(.leading, 10)
                .padding(.trailing, 8)
                .frame(height: Noir.heightRegular)
                .background(Noir.keyShape.fill(fill))
                .overlay(Noir.keyShape.strokeBorder(Noir.theme.increaseContrast ? Noir.hairline : .clear, lineWidth: 1))
                .contentShape(Noir.keyShape)
                .cappedWidth(maxWidth)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hover = $0 }
            .focused($focused)
            .noirFocusRing(Noir.keyShape, isFocused: focused)
            .accessibilityRepresentation {
                // A native picker exposes one control with its selected value. The custom
                // Menu label otherwise becomes two identically named, valueless buttons.
                Picker(title, selection: Binding(get: { selection }, set: { value in
                    if isOptionEnabled(value) { selection = value }
                })) {
                    ForEach(subviews) { option in
                        if let tag = option.containerValues.tag(for: Selection.self), isOptionEnabled(tag) || tag == selection {
                            option.tag(tag)
                        }
                    }
                }
                .pickerStyle(.menu)
                .accessibilityLabel(Text(title))
            }
        }
    }

    private var fill: Color { hover ? Noir.roundKeyHover : Noir.roundKey }
}

/// Sizes a view to its ideal width but never wider than `max` (or the space offered), so long values
/// truncate instead of pushing the layout wider.
struct CappedWidthLayout: Layout {
    let max: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let s = subviews.first else { return .zero }
        let ideal = s.sizeThatFits(.unspecified)
        let w = Swift.min(ideal.width, max, proposal.width ?? .infinity)
        return s.sizeThatFits(ProposedViewSize(width: w, height: proposal.height ?? ideal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

extension View {
    /// Ideal width, capped at `max` (see `CappedWidthLayout`).
    public func cappedWidth(_ max: CGFloat) -> some View { CappedWidthLayout(max: max) { self } }
}

// MARK: - Segmented

/// A segmented control: a grey tray with a raised, lighter segment.
public struct NoirSegmented<Selection: Hashable, Content: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Selection
    let content: Content

    public init(_ title: LocalizedStringKey, selection: Binding<Selection>, @ViewBuilder content: () -> Content) {
        self.title = title
        _selection = selection
        self.content = content()
    }

    public var body: some View {
        Group(subviews: content) { subviews in
            NoirKeyTray {
                ForEach(subviews) { sub in
                    let tag = sub.containerValues.tag(for: Selection.self)
                    let on = tag == selection
                    Button { if let tag { selection = tag } } label: {
                        sub.font(Noir.label(12)).lineLimit(1)
                    }
                    .buttonStyle(NoirTrayKeyStyle(isOn: on))
                    .accessibilityAddTraits(on ? [.isSelected] : [])
                }
            }
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(title))
        }
    }
}

// MARK: - Numbers

/// A minus and plus pair in a tray, each a 24 pt target. Holding repeats.
public struct NoirStepper: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double
    let label: LocalizedStringKey

    public init(_ label: LocalizedStringKey, value: Binding<Double>, in range: ClosedRange<Double>, step: Double = 1) {
        self.label = label
        _value = value
        self.range = range
        self.step = step
    }

    public var body: some View {
        NoirKeyTray(spacing: 0) {
            Button { nudge(-step) } label: { Image(systemName: "minus") }
                .buttonStyle(NoirTrayKeyStyle(width: 24, height: Noir.heightSmall))
                .buttonRepeatBehavior(.enabled)
                .disabled(value <= range.lowerBound)
                .accessibilityLabel(Text("Decrease"))
            Button { nudge(step) } label: { Image(systemName: "plus") }
                .buttonStyle(NoirTrayKeyStyle(width: 24, height: Noir.heightSmall))
                .buttonRepeatBehavior(.enabled)
                .disabled(value >= range.upperBound)
                .accessibilityLabel(Text("Increase"))
        }
        .accessibilityElement()
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(String(format: "%g", value)))
        .accessibilityAdjustableAction { dir in nudge(dir == .increment ? step : -step) }
    }

    private func nudge(_ d: Double) { value = min(max(value + d, range.lowerBound), range.upperBound) }
}

extension NoirStepper {
    /// Integer stepper.
    public init(_ label: LocalizedStringKey, value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1) {
        self.init(label, value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
                  in: Double(range.lowerBound)...Double(range.upperBound), step: Double(step))
    }
}

/// A number in a field with a minus and plus pair and an optional unit.
public struct NoirNumberField: View {
    let label: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double
    var unit: String?
    var fractionDigits: Int
    var fieldWidth: CGFloat

    public init(_ label: LocalizedStringKey, value: Binding<Double>, in range: ClosedRange<Double>, step: Double = 1,
                unit: String? = nil, fractionDigits: Int = 0, fieldWidth: CGFloat = 64) {
        self.label = label
        _value = value
        self.range = range
        self.step = step
        self.unit = unit
        self.fractionDigits = fractionDigits
        self.fieldWidth = fieldWidth
    }

    public var body: some View {
        HStack(spacing: 6) {
            TextField(label, value: Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) }),
                      format: .number.precision(.fractionLength(0...fractionDigits)))
                .multilineTextAlignment(.trailing)
                .font(Noir.label(12.5))
                .frame(width: fieldWidth)
                .accessibilityLabel(Text(label))
            if let unit { Text(unit).noirCaption().fixedSize() }
            NoirStepper(label, value: $value, in: range, step: step)
        }
        .fixedSize()
    }
}

extension NoirNumberField {
    /// Integer variant.
    public init(_ label: LocalizedStringKey, value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1, unit: String? = nil, fieldWidth: CGFloat = 64) {
        self.init(label, value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
                  in: Double(range.lowerBound)...Double(range.upperBound), step: Double(step), unit: unit, fieldWidth: fieldWidth)
    }
}

// MARK: - Slider

/// A labelled horizontal slider: a dark track, a green fill and a flat grey thumb. Arrow keys step,
/// ⌥-drag is fine, double-click resets (when a default is given), VoiceOver adjusts it.
public struct NoirSlider: View {
    let label: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double?
    var defaultValue: Double?
    var valueText: ((Double) -> String)?
    /// Fills the track up to the thumb. Off where the left end isn't "none", such as zoom.
    var showsFill = true
    @FocusState private var focused: Bool
    @State private var dragStart: Double?
    @Environment(\.isEnabled) private var isEnabled

    public init(_ label: LocalizedStringKey, value: Binding<Double>, in range: ClosedRange<Double>, step: Double? = nil,
                defaultValue: Double? = nil, showsFill: Bool = true, valueText: ((Double) -> String)? = nil) {
        self.label = label
        _value = value
        self.range = range
        self.showsFill = showsFill
        self.step = step
        self.defaultValue = defaultValue
        self.valueText = valueText
    }

    private var fraction: Double { (value - range.lowerBound) / max(range.upperBound - range.lowerBound, 1e-12) }

    public var body: some View {
        HStack(spacing: 8) {
            GeometryReader { geo in
                let w = geo.size.width
                let thumb: CGFloat = 16
                ZStack(alignment: .leading) {
                    Capsule().fill(Noir.sliderTrack).overlay(Capsule().strokeBorder(Noir.theme.increaseContrast ? Noir.hairline : .clear, lineWidth: 1)).frame(height: 4)
                    Capsule().fill(showsFill ? Noir.ok : .clear).frame(width: max(4, CGFloat(fraction) * (w - thumb) + thumb / 2), height: 4)
                    NoirThumb().frame(width: thumb, height: thumb).offset(x: CGFloat(fraction) * (w - thumb))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    let fine = NSEvent.modifierFlags.contains(.option)
                    if fine {
                        if dragStart == nil { dragStart = fraction }
                        set(fraction: (dragStart ?? 0) + Double(g.translation.width / max(w, 1)) / 10)
                    } else {
                        set(fraction: Double((g.location.x - thumb / 2) / max(w - thumb, 1)))
                    }
                }.onEnded { _ in dragStart = nil })
                .onTapGesture(count: 2) { if let defaultValue { value = defaultValue } }
            }
            .frame(minWidth: 80)
            .frame(height: 24)
            .noirFocusRing(Capsule(), isFocused: focused)
            if let valueText {
                Text(valueText(value)).font(Noir.label(11)).foregroundStyle(Noir.ink).monospacedDigit().lineLimit(1).fixedSize()
            }
        }
        .opacity(isEnabled ? 1 : 0.45)
        .focusable(isEnabled)
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { nudge(-1); return .handled }
        .onKeyPress(.downArrow) { nudge(-1); return .handled }
        .onKeyPress(.rightArrow) { nudge(1); return .handled }
        .onKeyPress(.upArrow) { nudge(1); return .handled }
        .accessibilityElement()
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(valueText?(value) ?? String(format: "%g", value)))
        .accessibilityAdjustableAction { dir in nudge(dir == .increment ? 1 : -1) }
    }

    private func set(fraction f: Double) {
        var v = range.lowerBound + min(max(f, 0), 1) * (range.upperBound - range.lowerBound)
        if let step, step > 0 { v = (v / step).rounded() * step }
        value = min(max(v, range.lowerBound), range.upperBound)
    }

    private func nudge(_ dir: Double) {
        let s = step ?? (range.upperBound - range.lowerBound) / 100
        value = min(max(value + dir * s, range.lowerBound), range.upperBound)
    }
}

// MARK: - Checkbox

/// A check box (16 pt in a 24 pt target) with an SF label: for lists of options where several
/// can be on. Use the switch for settings.
public struct NoirCheckbox: View {
    let label: LocalizedStringKey
    @Binding var isOn: Bool
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled

    public init(_ label: LocalizedStringKey, isOn: Binding<Bool>) {
        self.label = label
        _isOn = isOn
    }

    private var box: RoundedRectangle { RoundedRectangle(cornerRadius: Noir.radiusTag, style: .continuous) }

    public var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 8) {
                ZStack {
                    box.fill(isOn ? Noir.accent : Noir.field)
                    box.strokeBorder(isOn ? .clear : Noir.ink3, lineWidth: 1)
                    if isOn { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.white) }
                }
                .frame(width: 16, height: 16)
                .frame(width: 24, height: 24)
                .noirFocusRing(box.inset(by: 4), isFocused: focused)
                Text(label).font(.body).foregroundStyle(Noir.ink)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .focused($focused)
        .accessibilityRepresentation { Toggle(isOn: $isOn) { Text(label) } }
    }
}

// MARK: - Disclosure

/// A disclosure row: a 24 pt chevron and a title; the content shows below when open.
public struct NoirDisclosure<Content: View>: View {
    let title: LocalizedStringKey
    @Binding var isExpanded: Bool
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ title: LocalizedStringKey, isExpanded: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.title = title
        _isExpanded = isExpanded
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { isExpanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 24, height: 24)
                    Text(title).noirCaption(12, color: Noir.ink)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))
            if isExpanded { content }
        }
        .animation(Motion.adaptive(reduceMotion, Motion.quick), value: isExpanded)
    }
}

// MARK: - Search field

/// A search field with a magnifier and a clear key.
public struct NoirSearchField: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    @FocusState private var focused: Bool
    @Environment(\.noirSurface) private var surface

    public init(_ prompt: LocalizedStringKey = "Search", text: Binding<String>) {
        self.prompt = prompt
        _text = text
    }

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)).foregroundStyle(Noir.ink2)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.body)
                .foregroundStyle(Noir.ink)
                .focused($focused)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 12)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Noir.ink2)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, text.isEmpty ? 9 : 2)
        .frame(height: Noir.heightRegular)
        .noirField(on: surface)
        .noirFocusRing(Noir.keyShape, isFocused: focused)
    }
}

// MARK: - Text field

/// Single-line fields, 28 high.
public struct NoirFieldStyle: TextFieldStyle {
    public init() {}
    public func _body(configuration: TextField<Self._Label>) -> some View {
        NoirFieldBody(content: configuration)
    }
}

nonisolated private struct NoirFieldBody<Content: View>: View {
    let content: Content
    @FocusState private var focused: Bool
    @Environment(\.noirSurface) private var surface

    @MainActor var body: some View {
        content
            .textFieldStyle(.plain)
            .font(.body)
            .foregroundStyle(Noir.ink)
            .focused($focused)
            .padding(.horizontal, 9)
            .frame(minHeight: Noir.heightRegular)
            .noirField(on: surface)
            .noirFocusRing(Noir.keyShape, isFocused: focused)
    }
}

extension View {
    /// The fill and outline of a field on `surface`: one step darker than a bar, one step lighter than a panel.
    @MainActor func noirField(on surface: NoirSurface) -> some View {
        background(Noir.keyShape.fill(surface == .tray || surface == .card ? Noir.fieldRaised : Noir.field))
            .overlay(Noir.keyShape.strokeBorder(Noir.hairline, lineWidth: 1))
    }
}

extension TextFieldStyle where Self == NoirFieldStyle {
    public static var noir: NoirFieldStyle { NoirFieldStyle() }
}

/// A multi-line text area. `isCode` sets it in a monospaced font.
public struct NoirTextArea: View {
    let label: LocalizedStringKey
    @Binding var text: String
    var minHeight: CGFloat
    var isCode: Bool
    @FocusState private var focused: Bool

    public init(_ label: LocalizedStringKey, text: Binding<String>, minHeight: CGFloat = 80, isCode: Bool = false) {
        self.isCode = isCode
        self.label = label
        _text = text
        self.minHeight = minHeight
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous)
        TextEditor(text: $text)
            .font(isCode ? Noir.code(12) : .body)
            .scrollContentBackground(.hidden)
            .focused($focused)
            .padding(8)
            .frame(minHeight: minHeight)
            .background(shape.fill(Noir.field))
            .overlay(shape.strokeBorder(Noir.hairline, lineWidth: 1))
            .noirFocusRing(shape, isFocused: focused)
            .accessibilityLabel(Text(label))
    }
}

// MARK: - List

/// A list of rows on a content area (`List` / `Table` replacement): hover and selected states,
/// arrow keys move the selection, Return runs `onOpen`, and an empty state when there are no rows.
public struct NoirList<Item: Identifiable, Row: View>: View {
    let items: [Item]
    @Binding var selection: Item.ID?
    let emptyMessage: LocalizedStringKey
    let onOpen: ((Item) -> Void)?
    let row: (Item) -> Row
    @FocusState private var focused: Bool

    public init(_ items: [Item], selection: Binding<Item.ID?>, emptyMessage: LocalizedStringKey = "Nothing here yet.",
                onOpen: ((Item) -> Void)? = nil, @ViewBuilder row: @escaping (Item) -> Row) {
        self.items = items
        _selection = selection
        self.emptyMessage = emptyMessage
        self.onOpen = onOpen
        self.row = row
    }

    public var body: some View {
        if items.isEmpty {
            Text(emptyMessage).font(.body).foregroundStyle(Noir.ink2)
                .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 24)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(items) { item in
                            NoirListRow(isSelected: selection == item.id) { row(item) }
                                .id(item.id)
                                .onTapGesture { selection = item.id }
                                .simultaneousGesture(TapGesture(count: 2).onEnded { onOpen?(item) })
                        }
                    }
                    .padding(4)
                }
                .scrollIndicators(.automatic)
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onKeyPress(.downArrow) { move(1, proxy); return .handled }
                .onKeyPress(.upArrow) { move(-1, proxy); return .handled }
                .onKeyPress(.return) {
                    if let s = selection, let item = items.first(where: { $0.id == s }) { onOpen?(item) }
                    return .handled
                }
            }
        }
    }

    private func move(_ d: Int, _ proxy: ScrollViewProxy) {
        let idx = items.firstIndex { $0.id == selection } ?? (d > 0 ? -1 : items.count)
        let next = min(max(idx + d, 0), items.count - 1)
        selection = items[next].id
        proxy.scrollTo(items[next].id)
    }
}

/// One row with hover and selected states.
public struct NoirListRow<Content: View>: View {
    let isSelected: Bool
    let content: Content
    @State private var hover = false

    public init(isSelected: Bool = false, @ViewBuilder content: () -> Content) {
        self.isSelected = isSelected
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous)
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background(shape.fill(isSelected ? Noir.cardSelected : (hover ? Noir.cardHover : Noir.card)))
            .overlay(shape.strokeBorder(isSelected ? Noir.selectedBorder.color : Noir.cardBorder, lineWidth: isSelected ? Noir.selectedBorder.width : 1))
            .contentShape(shape)
            .onHover { hover = $0 }
            .environment(\.noirSurface, .card)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
