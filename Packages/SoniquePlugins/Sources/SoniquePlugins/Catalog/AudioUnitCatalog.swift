import AVFAudio
import Foundation
import Observation

/// The effect browser's model: every hosted Audio Unit plus favorites, disabled units, grouping and search.
///
/// Scans run off the main actor. When `rescanAutomatically` is on, the catalog observes
/// `AVAudioUnitComponentManager.registrationsChangedNotification` (a plug-in was installed,
/// removed or an app extension registered) and rescans by itself; "Rescan" calls `rescan()`.
@MainActor @Observable
public final class AudioUnitCatalog {
    /// A titled group of components for list/menu display.
    public struct Section: Identifiable, Hashable, Sendable {
        public var id: String { title }
        public var title: String
        public var components: [AudioUnitComponentInfo]
    }

    /// Every scanned component, including disabled ones.
    public private(set) var components: [AudioUnitComponentInfo] = []
    public private(set) var isScanning = false
    public private(set) var lastScanDate: Date?
    /// Favorites, disabled units and grouping; persisted on every change.
    public private(set) var preferences: AudioUnitPreferences

    @ObservationIgnored private let store: AudioUnitPreferencesStore
    @ObservationIgnored private var registrationObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var scanGeneration = 0

    /// - Parameters:
    ///   - store: where favorites/disabled lists persist.
    ///   - observeRegistrations: rescan when the system's component registrations change.
    public init(store: AudioUnitPreferencesStore = .standard, observeRegistrations: Bool = true) {
        self.store = store
        preferences = store.load()
        if observeRegistrations {
            registrationObserver = NotificationCenter.default.addObserver(
                forName: AVAudioUnitComponentManager.registrationsChangedNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.preferences.rescanAutomatically else { return }
                    Task { await self.rescan() }
                }
            }
        }
    }

    isolated deinit {
        if let registrationObserver { NotificationCenter.default.removeObserver(registrationObserver) }
    }

    // MARK: Scanning

    /// Re-queries the system registry off the main actor and publishes the result.
    public func rescan() async {
        scanGeneration += 1
        let generation = scanGeneration
        isScanning = true
        let found = await Task.detached(priority: .userInitiated) { AudioUnitScanner.scan() }.value
        guard generation == scanGeneration else { return }
        components = found
        lastScanDate = Date()
        isScanning = false
    }

    /// Scans synchronously (small registries, tests, first launch before UI appears).
    public func scanNow() {
        scanGeneration += 1
        components = AudioUnitScanner.scan()
        lastScanDate = Date()
        isScanning = false
    }

    // MARK: Lookup and search

    public func component(_ id: AudioUnitComponentID) -> AudioUnitComponentInfo? {
        components.first { $0.id == id }
    }

    /// Components of the given kinds matching `query`, excluding disabled ones unless asked.
    public func search(_ query: String = "", kinds: Set<AudioUnitKind> = Set(AudioUnitKind.allCases), includeDisabled: Bool = false) -> [AudioUnitComponentInfo] {
        components.filter { info in
            kinds.contains(info.kind) && (includeDisabled || !isDisabled(info.id)) && info.matches(query)
        }
    }

    /// Enabled effects (effects + music effects) for the Effect menu and racks.
    public var effects: [AudioUnitComponentInfo] { search(kinds: [.effect, .musicEffect]) }

    /// Enabled generators for the Generate menu.
    public var generators: [AudioUnitComponentInfo] { search(kinds: [.generator]) }

    /// Favorite components that are installed and enabled.
    public var favorites: [AudioUnitComponentInfo] {
        components.filter { preferences.favorites.contains($0.id) && !isDisabled($0.id) }
    }

    /// Grouped search results using the preferred (or given) grouping; favorites come first when present.
    public func sections(query: String = "", kinds: Set<AudioUnitKind> = Set(AudioUnitKind.allCases), grouping: AudioUnitGrouping? = nil, includeDisabled: Bool = false) -> [Section] {
        let matches = search(query, kinds: kinds, includeDisabled: includeDisabled)
        var sections = [Section]()
        let favorites = matches.filter { preferences.favorites.contains($0.id) }
        if !favorites.isEmpty { sections.append(Section(title: String(localized: "Favorites"), components: favorites)) }
        switch grouping ?? preferences.grouping {
        case .flat:
            let sorted = matches.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if !sorted.isEmpty { sections.append(Section(title: String(localized: "All Audio Units"), components: sorted)) }
        case .manufacturer:
            let groups = Dictionary(grouping: matches, by: \.manufacturerName)
            for name in groups.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                sections.append(Section(title: name, components: groups[name] ?? []))
            }
        case .type:
            for kind in AudioUnitKind.allCases {
                let items = matches.filter { $0.kind == kind }
                if !items.isEmpty { sections.append(Section(title: kind.sectionTitle, components: items)) }
            }
        }
        return sections
    }

    // MARK: Favorites, disabled units, grouping

    public func isFavorite(_ id: AudioUnitComponentID) -> Bool { preferences.favorites.contains(id) }

    public func isDisabled(_ id: AudioUnitComponentID) -> Bool { preferences.disabled.contains(id) }

    public func setFavorite(_ id: AudioUnitComponentID, _ favorite: Bool) {
        update { if favorite { $0.favorites.insert(id) } else { $0.favorites.remove(id) } }
    }

    public func toggleFavorite(_ id: AudioUnitComponentID) { setFavorite(id, !isFavorite(id)) }

    /// Disabled units are hidden from menus and refused by `AudioUnitLoader`-backed factories.
    public func setDisabled(_ id: AudioUnitComponentID, _ disabled: Bool) {
        update { if disabled { $0.disabled.insert(id) } else { $0.disabled.remove(id) } }
    }

    public func setGrouping(_ grouping: AudioUnitGrouping) { update { $0.grouping = grouping } }

    public func setRescanAutomatically(_ enabled: Bool) { update { $0.rescanAutomatically = enabled } }

    private func update(_ change: (inout AudioUnitPreferences) -> Void) {
        var copy = preferences
        change(&copy)
        guard copy != preferences else { return }
        preferences = copy
        do {
            try store.save(copy)
        } catch {
            PluginsLog.catalog.error("Could not save Audio Unit preferences: \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension AudioUnitKind {
    /// Section title used by type grouping.
    public var sectionTitle: String {
        switch self {
        case .effect: String(localized: "Effects")
        case .musicEffect: String(localized: "Music Effects")
        case .generator: String(localized: "Generators")
        }
    }
}
