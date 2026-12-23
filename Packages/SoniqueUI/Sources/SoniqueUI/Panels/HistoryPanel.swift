import SoniqueCore
import SwiftUI

/// Undo history: every step. Click (or the arrow keys) to go back to a step. Step sizes and Clear Undo
/// History… are in the header's ⋯ menu (P-37).
struct HistoryPanel: View {
    @Bindable var model: DocumentModel
    @State private var sizes: [Int64] = []
    @FocusState private var focused: Bool

    var body: some View {
        let history = model.store.history
        VStack(alignment: .leading, spacing: 0) {
            Text(history.entries.count > 1 ? "Click a step to go back to it. Later steps stay until you make a new edit." : "Your edits appear here as you make them. Click one to go back to it.")
                .font(Noir.detailFont).foregroundStyle(Noir.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, PanelHeader.padding)
                .padding(.top, 10)
                .padding(.bottom, 4)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(history.entries.enumerated()), id: \.element.id) { i, e in
                            NoirListRow(isSelected: i == history.current) {
                                HStack(spacing: 8) {
                                    Image(systemName: i == history.current ? "arrowtriangle.right.fill" : (i > history.current ? "arrow.uturn.forward" : "circle.fill"))
                                        .font(.system(size: i == history.current ? 9 : 6))
                                        .foregroundStyle(i == history.current ? Noir.ink : Noir.ink2)
                                        .frame(width: 14)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(e.name).font(.body).foregroundStyle(i > history.current ? Noir.ink2 : Noir.ink)
                                        Text(e.date, style: .time).font(Noir.detailFont).foregroundStyle(Noir.ink2)
                                    }
                                    Spacer()
                                    if model.panelState.showStepSizes, i < sizes.count, sizes[i] > 0 {
                                        Text(ByteCountFormatter.string(fromByteCount: sizes[i], countStyle: .file)).font(Noir.label(10)).foregroundStyle(Noir.ink2)
                                    }
                                }
                            }
                            .id(i)
                            .onTapGesture { model.store.jump(toHistoryIndex: i) }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(i == history.current ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { model.store.jump(toHistoryIndex: i) }
                            .accessibilityHint(i > history.current ? "Redo to this step" : "Go back to this step")
                        }
                    }
                    .padding(6)
                }
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onKeyPress(.upArrow) { step(-1, proxy); return .handled }
                .onKeyPress(.downArrow) { step(1, proxy); return .handled }
                .onChange(of: history.current) { _, c in proxy.scrollTo(c) }
            }
        }
        .task(id: "\(history.entries.count)\(model.panelState.showStepSizes)") {
            if model.panelState.showStepSizes { sizes = model.store.historySizes() }
        }
    }

    private func step(_ d: Int, _ proxy: ScrollViewProxy) {
        let h = model.store.history
        let n = min(max(h.current + d, 0), h.entries.count - 1)
        model.store.jump(toHistoryIndex: n)
        proxy.scrollTo(n)
    }
}
