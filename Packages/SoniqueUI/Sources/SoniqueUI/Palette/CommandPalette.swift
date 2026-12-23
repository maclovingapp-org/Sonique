import AppKit
import SwiftUI

/// One row in the command palette.
struct PaletteItem: Identifiable, Hashable {
    let id: CommandID
    let title: String
    let category: String
    let systemImage: String?
    let shortcut: String?
    let score: Int
    /// Nil when the command can run; otherwise why it cannot.
    let disabledReason: String?
    /// Toggles show a check when on.
    let isChecked: Bool
}

/// Fuzzy matching: consecutive and word-start matches score higher.
enum FuzzyMatch {
    static func score(_ query: String, in text: String) -> Int? {
        let q = query.lowercased().filter { !$0.isWhitespace }
        guard !q.isEmpty else { return 0 }
        let t = Array(text.lowercased())
        var score = 0, ti = 0, streak = 0
        for ch in q {
            var found = false
            while ti < t.count {
                defer { ti += 1 }
                if t[ti] == ch {
                    streak += 1
                    score += 1 + streak * 2 + ((ti == 0 || t[ti - 1] == " " || t[ti - 1] == "▸") ? 6 : 0)
                    found = true
                    break
                }
                streak = 0
            }
            if !found { return nil }
        }
        if text.lowercased().hasPrefix(query.lowercased()) { score += 20 }
        return score
    }
}

/// A titled group of palette rows.
struct PaletteSection: Identifiable {
    let title: String
    let items: [PaletteItem]
    var id: String { title }
}

@MainActor
@Observable
final class CommandPaletteModel {
    var query = "" { didSet { selectedIndex = 0; movedByKeyboard = true } }
    var selectedIndex = 0
    /// The list scrolls to the selection only after keyboard moves, never on hover (C-21).
    var movedByKeyboard = false
    weak var document: DocumentModel?
    var dismiss: () -> Void = {}

    /// Shown with an empty query, after Recent.
    static let suggested: [CommandID] = ["file.importAudio", "transport.record", "edit.split", "file.exportAudio", "tracks.addMono", "view.panel.mixer"]
    static let recentKey = "SoniquePaletteRecent"
    static let pageSize = 8

    static var recentIDs: [CommandID] {
        get { (UserDefaults.standard.stringArray(forKey: recentKey) ?? []).map(CommandID.init(rawValue:)) }
        set { UserDefaults.standard.set(newValue.map(\.rawValue), forKey: recentKey) }
    }

    private func item(_ c: SoniqueCommand, score: Int, ctx: CommandContext) -> PaletteItem {
        let a = c.availability(ctx)
        let enabled = a.isEnabled
        let reason: String? = enabled ? nil : (a.reason ?? "Not available right now")
        return PaletteItem(id: c.id, title: c.searchTitle, category: c.category, systemImage: c.systemImage,
                           shortcut: CommandRegistry.shared.shortcut(for: c.id)?.displayString, score: score,
                           disabledReason: reason, isChecked: c.isChecked?(ctx) ?? false)
    }

    /// Recent then Suggested for an empty query; otherwise the best matches (runnable ones first).
    var sections: [PaletteSection] {
        let ctx = AppController.shared.context(for: document)
        let reg = CommandRegistry.shared
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            let recent = Self.recentIDs.compactMap { reg.command($0) }.filter { !$0.isHidden }.prefix(5).map { item($0, score: 0, ctx: ctx) }
            let recentSet = Set(recent.map(\.id))
            let suggested = Self.suggested.filter { !recentSet.contains($0) }.compactMap { reg.command($0) }.map { item($0, score: 0, ctx: ctx) }
            var out: [PaletteSection] = []
            if !recent.isEmpty { out.append(PaletteSection(title: "Recent", items: Array(recent))) }
            out.append(PaletteSection(title: "Suggested", items: suggested))
            return out
        }
        var out = [PaletteItem]()
        for c in reg.visible {
            guard let s = Self.score(query, for: c), s >= Self.minimumScore(for: query) else { continue }
            out.append(item(c, score: s, ctx: ctx))
        }
        let sorted = out.sorted {
            if ($0.disabledReason == nil) != ($1.disabledReason == nil) { return $0.disabledReason == nil }
            return $0.score == $1.score ? $0.title < $1.title : $0.score > $1.score
        }
        return [PaletteSection(title: "Commands", items: Array(sorted.prefix(60)))]
    }

    var items: [PaletteItem] { sections.flatMap(\.items) }

    /// The best of: the Search title, the menu title, the menu path, and keywords (keywords match whole words).
    static func score(_ query: String, for c: SoniqueCommand) -> Int? {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var best = [FuzzyMatch.score(query, in: c.searchTitle), FuzzyMatch.score(query, in: c.title),
                    FuzzyMatch.score(query, in: "\(c.category) ▸ \(c.title)").map { $0 - 4 }].compactMap { $0 }.max()
        for k in c.keywords where k.lowercased().hasPrefix(q) || q.hasPrefix(k.lowercased()) {
            best = max(best ?? 0, 30 + q.count)
        }
        return best
    }

    /// Fuzzy matches below this are noise ("cut" must not list "Count In Before Recording").
    static func minimumScore(for query: String) -> Int {
        let n = query.filter { !$0.isWhitespace }.count
        return n <= 2 ? 1 : n * 6
    }

    /// Moves the selection, wrapping around at either end.
    func move(_ delta: Int, count: Int, wrap: Bool = true) {
        movedByKeyboard = true
        guard count > 0 else { return }
        let n = selectedIndex + delta
        if wrap {
            selectedIndex = ((n % count) + count) % count
        } else {
            selectedIndex = min(max(n, 0), count - 1)
        }
    }

    func run(_ item: PaletteItem) {
        if let reason = item.disabledReason { document?.toast(reason, style: .warning); NSSound.beep(); return }
        dismiss()
        var recent = Self.recentIDs.filter { $0 != item.id }
        recent.insert(item.id, at: 0)
        Self.recentIDs = Array(recent.prefix(8))
        AppController.shared.run(item.id, document: document)
    }
}

struct CommandPaletteView: View {
    @Bindable var model: CommandPaletteModel
    @FocusState private var focused: Bool

    var body: some View {
        let sections = model.sections
        let items = sections.flatMap(\.items)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .semibold)).foregroundStyle(Noir.ink2)
                TextField("Search commands and effects", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .foregroundStyle(Noir.ink)
                    .focused($focused)
                    .onSubmit { if items.indices.contains(model.selectedIndex) { model.run(items[model.selectedIndex]) } }
                    .onKeyPress(.downArrow) { model.move(1, count: items.count); return .handled }
                    .onKeyPress(.upArrow) { model.move(-1, count: items.count); return .handled }
                    .onKeyPress(.pageDown) { model.move(CommandPaletteModel.pageSize, count: items.count, wrap: false); return .handled }
                    .onKeyPress(.pageUp) { model.move(-CommandPaletteModel.pageSize, count: items.count, wrap: false); return .handled }
                    .onKeyPress(.escape) { model.dismiss(); return .handled }
                    .accessibilityLabel("Search commands")
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            Rectangle().fill(Noir.line).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        let offsets = sectionOffsets(sections)
                        ForEach(Array(sections.enumerated()), id: \.element.id) { si, section in
                            Text(section.title).noirCaption().padding(.horizontal, 10).padding(.top, si == 0 ? 4 : 10).padding(.bottom, 2)
                            ForEach(Array(section.items.enumerated()), id: \.element.id) { i, item in
                                let index = offsets[si] + i
                                PaletteRow(item: item, selected: index == model.selectedIndex)
                                    .id(index)
                                    .onTapGesture { model.run(item) }
                                    .accessibilityAction { model.run(item) }
                                    .onHover { if $0 { model.movedByKeyboard = false; model.selectedIndex = index } }
                            }
                        }
                    }
                    .padding(6)
                }
                .onChange(of: model.selectedIndex) { _, i in if model.movedByKeyboard { proxy.scrollTo(i) } }
            }
            .frame(height: 360)
            .overlay {
                if items.isEmpty {
                    Text("No command matches “\(model.query)”.").font(.body).foregroundStyle(Noir.ink2)
                }
            }
        }
        .frame(width: 600)
        .noirFloatingSurface(RoundedRectangle(cornerRadius: Noir.radiusSheet, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Noir.radiusSheet, style: .continuous))
        .padding(40) // room for the one shadow inside the borderless panel
        .noirScreen()
        .onAppear { focused = true }
    }

    private func sectionOffsets(_ sections: [PaletteSection]) -> [Int] {
        var out: [Int] = []
        var n = 0
        for s in sections {
            out.append(n)
            n += s.items.count
        }
        return out
    }
}

/// A palette row: an icon when the command has one, the title and menu, a check for toggles that are
/// on, and the shortcut. Disabled commands are dimmed with the reason.
private struct PaletteRow: View {
    let item: PaletteItem
    let selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let icon = item.systemImage { Image(systemName: icon) } else { Color.clear }
            }
            .font(.system(size: 13))
            .foregroundStyle(Noir.ink2)
            .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.body).foregroundStyle(Noir.ink)
                Text(item.disabledReason ?? item.category.replacingOccurrences(of: " ▸ ", with: " › "))
                    .font(Noir.detailFont).foregroundStyle(Noir.ink2)
            }
            Spacer(minLength: 8)
            if item.isChecked {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Noir.ink).accessibilityLabel("On")
            }
            if let s = item.shortcut {
                Text(s).font(Noir.label(11.5)).foregroundStyle(Noir.ink2)
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 40)
        .opacity(item.disabledReason == nil ? 1 : 0.5)
        .background(RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous).fill(selected ? Noir.keyHover : Color.clear))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Owns the palette's borderless floating panel.
@MainActor
public final class CommandPaletteController {
    public static let shared = CommandPaletteController()
    private var panel: NSPanel?
    private let model = CommandPaletteModel()
    /// The panel is larger than the palette so its one shadow is not clipped.
    static let panelSize = NSSize(width: 680, height: 493)

    public func toggle(for document: DocumentModel?) {
        if let panel, panel.isVisible {
            close()
            return
        }
        model.document = document
        model.query = ""
        model.dismiss = { [weak self] in self?.close() }
        let p = panel ?? makePanel()
        panel = p
        if let parent = NSApp.keyWindow ?? NSApp.mainWindow {
            let f = parent.frame
            var origin = NSPoint(x: f.midX - Self.panelSize.width / 2, y: f.maxY - 70 - Self.panelSize.height)
            if let screen = parent.screen?.visibleFrame {
                origin.x = min(max(origin.x, screen.minX), screen.maxX - Self.panelSize.width)
                origin.y = min(max(origin.y, screen.minY), screen.maxY - Self.panelSize.height)
            }
            p.setFrameOrigin(origin)
        } else {
            p.center()
        }
        p.makeKeyAndOrderFront(nil)
    }

    func close() { panel?.orderOut(nil) }

    private func makePanel() -> NSPanel {
        let p = PalettePanel(contentRect: NSRect(origin: .zero, size: Self.panelSize), styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = true
        p.isMovableByWindowBackground = true
        p.contentView = NSHostingView(rootView: CommandPaletteView(model: model))
        p.onResign = { [weak self] in self?.close() }
        return p
    }
}

/// Borderless panel that can become key and closes when it loses focus.
final class PalettePanel: NSPanel {
    var onResign: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func resignKey() {
        super.resignKey()
        onResign?()
    }
}
