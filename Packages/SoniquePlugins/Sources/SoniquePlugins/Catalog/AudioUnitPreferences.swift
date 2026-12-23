import Foundation

/// How the effect browser groups Audio Units (Settings ▸ Effects ▸ Grouping).
public enum AudioUnitGrouping: String, Codable, Sendable, CaseIterable {
    /// One section per manufacturer ("Apple", "FabFilter", …).
    case manufacturer
    /// One section per component kind (Effects, Music Effects, Generators).
    case type
    /// A single alphabetical list.
    case flat
}

/// User choices about Audio Units that persist across launches.
public struct AudioUnitPreferences: Codable, Sendable, Hashable {
    public var favorites: Set<AudioUnitComponentID>
    /// Components hidden from menus and never instantiated.
    public var disabled: Set<AudioUnitComponentID>
    public var grouping: AudioUnitGrouping
    /// Rescan automatically when the system reports registration changes.
    public var rescanAutomatically: Bool

    public init(favorites: Set<AudioUnitComponentID> = [], disabled: Set<AudioUnitComponentID> = [], grouping: AudioUnitGrouping = .manufacturer, rescanAutomatically: Bool = true) {
        self.favorites = favorites
        self.disabled = disabled
        self.grouping = grouping
        self.rescanAutomatically = rescanAutomatically
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        favorites = try c.decodeIfPresent(Set<AudioUnitComponentID>.self, forKey: .favorites) ?? []
        disabled = try c.decodeIfPresent(Set<AudioUnitComponentID>.self, forKey: .disabled) ?? []
        grouping = try c.decodeIfPresent(AudioUnitGrouping.self, forKey: .grouping) ?? .manufacturer
        rescanAutomatically = try c.decodeIfPresent(Bool.self, forKey: .rescanAutomatically) ?? true
    }
}

/// Persists `AudioUnitPreferences` as a small JSON file.
///
/// Default location: `Application Support/Sonique/AudioUnitPreferences.json` — inside the app's
/// sandbox container for the shipping app. A JSON file (rather than UserDefaults) keeps the sets
/// human-readable, lets tests point at a temporary directory, and survives a defaults reset.
public struct AudioUnitPreferencesStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// The store at the default Application Support location.
    public static var standard: AudioUnitPreferencesStore {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return AudioUnitPreferencesStore(fileURL: base.appending(path: "Sonique", directoryHint: .isDirectory).appending(path: "AudioUnitPreferences.json"))
    }

    /// Reads the preferences; missing or unreadable files yield defaults.
    public func load() -> AudioUnitPreferences {
        guard let data = try? Data(contentsOf: fileURL) else { return AudioUnitPreferences() }
        do {
            return try JSONDecoder().decode(AudioUnitPreferences.self, from: data)
        } catch {
            PluginsLog.catalog.error("Unreadable Audio Unit preferences: \(error.localizedDescription, privacy: .public)")
            return AudioUnitPreferences()
        }
    }

    /// Writes atomically, creating the parent directory.
    public func save(_ preferences: AudioUnitPreferences) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(preferences).write(to: fileURL, options: .atomic)
    }
}
