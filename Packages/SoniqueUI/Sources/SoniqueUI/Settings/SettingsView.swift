import SwiftUI

/// Which Settings pane is showing; remembers the last one between launches.
@MainActor
@Observable
public final class SettingsNavigation {
    static let lastPaneKey = "SoniqueSettingsLastPane"

    public var selection: SettingsPane {
        didSet { UserDefaults.standard.set(selection.rawValue, forKey: Self.lastPaneKey) }
    }

    public init() {
        selection = UserDefaults.standard.string(forKey: Self.lastPaneKey).flatMap(SettingsPane.init(rawValue:)) ?? .general
    }
}

/// The Settings window: a 220 pt sidebar (search, then the panes; arrow keys move between them) and the
/// selected pane's sections.
public struct SettingsView: View {
    @Bindable var navigation: SettingsNavigation
    @State private var search = ""
    @FocusState private var listFocused: Bool

    public init(navigation: SettingsNavigation) { self.navigation = navigation }

    private var panes: [SettingsPane] { SettingsPane.matching(search) }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 220)
            Rectangle().fill(Noir.line).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                Text(navigation.selection.title)
                    .font(Noir.pageTitleFont)
                    .foregroundStyle(Noir.ink)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 24)
                    .padding(.top, 38)
                    .padding(.bottom, 12)
                ScrollView {
                    SettingsPaneView(pane: navigation.selection)
                        .frame(maxWidth: 640, alignment: .leading)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 24)
                }
                .id(navigation.selection)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .noirScreen()
        .noirWindowBackground()
        .onChange(of: search) { _, _ in
            if let first = panes.first, !panes.contains(navigation.selection) { navigation.selection = first }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            NoirSearchField("Search settings", text: $search)
                .padding(.top, 40)
                .padding(.horizontal, 12)
                .accessibilityIdentifier("settings.search")
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(panes) { pane in
                            SettingsSidebarRow(pane: pane, selected: navigation.selection == pane, matches: pane.matchingKeywords(search)) {
                                navigation.selection = pane
                            }
                            .id(pane)
                        }
                        if panes.isEmpty {
                            Text("No setting matches “\(search)”.").font(Noir.detailFont).foregroundStyle(Noir.ink2).padding(10)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 12)
                }
                .focusable()
                .focused($listFocused)
                .focusEffectDisabled()
                .onKeyPress(.downArrow) { move(1, proxy); return .handled }
                .onKeyPress(.upArrow) { move(-1, proxy); return .handled }
                .onAppear { listFocused = true }
            }
        }
        .background(Noir.body)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings sections")
    }

    private func move(_ d: Int, _ proxy: ScrollViewProxy) {
        let list = panes
        guard !list.isEmpty else { return }
        let i = list.firstIndex(of: navigation.selection) ?? 0
        let n = min(max(i + d, 0), list.count - 1)
        navigation.selection = list[n]
        proxy.scrollTo(list[n])
    }
}

/// A sidebar row; the selected one is a raised graphite key.
private struct SettingsSidebarRow: View {
    let pane: SettingsPane
    let selected: Bool
    let matches: [String]
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Image(systemName: pane.systemImage).frame(width: 20).foregroundStyle(selected ? Noir.ink : Noir.ink2).accessibilityHidden(true)
                    Text(pane.title).font(.body).foregroundStyle(Noir.ink).lineLimit(1)
                }
                ForEach(matches.prefix(3), id: \.self) { m in
                    Text(m).font(Noir.detailFont).foregroundStyle(Noir.ink2).lineLimit(1).padding(.leading, 28)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(Noir.keyShape.fill(selected ? Noir.keyRaised : (hover ? Noir.key : Color.clear)))
            .contentShape(Noir.keyShape)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(pane.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings.pane.\(pane.rawValue)")
    }
}

/// One pane's sections.
struct SettingsPaneView: View {
    let pane: SettingsPane
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            switch pane {
            case .general: GeneralPane(settings: settings)
            case .audioSetup: AudioPane(settings: settings)
            case .recording: RecordingPane(settings: settings)
            case .playback: PlaybackPane(settings: settings)
            case .editing: EditingPane(settings: settings)
            case .appearance: AppearancePane(settings: settings)
            case .files: FilesPane(settings: settings)
            case .effects: EffectsPane(settings: settings)
            case .shortcuts: ShortcutsPane(settings: settings)
            case .advanced: AdvancedPane(settings: settings)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// A number with a unit in a settings row.
struct NumberSetting: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    let unit: String
    var fractionDigits = 2

    var body: some View {
        NoirRow(title) {
            NoirNumberField(title, value: $value, in: range, step: step, unit: unit, fractionDigits: fractionDigits)
        }
    }
}

/// The one label every pane reset uses.
struct RestoreDefaultsRow: View {
    let detail: LocalizedStringKey
    let action: () -> Void
    @State private var confirm = false

    var body: some View {
        NoirRow("Restore Defaults", detail: detail) {
            Button("Restore Defaults") { confirm = true }.buttonStyle(.noirCompact)
        }
        .confirmationDialog("Restore the defaults?", isPresented: $confirm) {
            Button("Restore Defaults", role: .destructive, action: action)
        } message: {
            Text("The settings in this section go back to how Sonique came.")
        }
    }
}
