import SoniqueCore
import SwiftUI

/// An editable time in the current time format (a capsule field, mono). Commits on Return and when it
/// loses focus, accepting partial input ("1:30") in any format; Esc reverts.
struct TimeField: View {
    let label: LocalizedStringKey
    let value: Double
    let format: TimeFormat
    let context: TimeContext
    let commit: (Double) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(label, text: $text)
            .font(Noir.label(12).monospacedDigit())
            .focused($focused)
            .frame(minWidth: 110)
            .onSubmit(apply)
            .onExitCommand { text = format.format(value, context: context); focused = false }
            .onChange(of: focused) { _, f in if !f { apply() } }
            .onAppear { text = format.format(value, context: context) }
            .onChange(of: value) { _, v in if !focused { text = format.format(v, context: context) } }
            .onChange(of: format) { _, f in text = f.format(value, context: context) }
            .accessibilityLabel(Text(label))
    }

    private func apply() {
        if let t = MainTime.parse(text, format: format, context: context), t != value { commit(max(0, t)) }
        text = format.format(value, context: context)
    }
}
