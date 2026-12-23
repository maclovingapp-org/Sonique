import Foundation

/// A user preset file on disk.
public struct AudioUnitUserPreset: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public var name: String
    public var url: URL
    /// False for presets found in a read-only location (the real `~/Library/Audio/Presets` seen from the sandbox).
    public var isWritable: Bool
}

/// User `.aupreset` files in the standard `<root>/<Manufacturer>/<Unit name>/<Preset>.aupreset` layout.
///
/// Location: the system-wide convention is `~/Library/Audio/Presets`, used directly when Sonique
/// runs unsandboxed (tests, debug tools). Inside the App Sandbox the container's `Library/Audio` is
/// a symlink to the real `~/Library/Audio`, which the sandbox lets Sonique read but not write
/// (writing would need a temporary-exception entitlement Sonique does not carry). Sandboxed builds
/// therefore save user presets in the container, under
/// `Library/Application Support/Sonique/Audio Unit Presets/` (same layout), and additionally list
/// and load presets found in the real `~/Library/Audio/Presets` (Logic, GarageBand, AU Lab).
/// Arbitrary files move in and out through `install(presetAt:for:)`,
/// `AudioUnitHost.importPreset(from:)` and `exportPreset(named:to:)` with open/save panel URLs.
public struct AudioUnitPresetStore: Sendable {
    /// Where new presets are written.
    public let root: URL
    /// Extra read-only roots that are listed too.
    public let additionalRoots: [URL]

    public init(root: URL, additionalRoots: [URL] = []) {
        self.root = root
        self.additionalRoots = additionalRoots
    }

    /// The standard store for this process (see type documentation).
    public static var standard: AudioUnitPresetStore {
        let real = realHomeDirectory.appending(path: "Library/Audio/Presets", directoryHint: .isDirectory)
        guard isSandboxed else { return AudioUnitPresetStore(root: real) }
        let support = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appending(path: "Library/Application Support", directoryHint: .isDirectory)
        let container = support.appending(path: "Sonique/Audio Unit Presets", directoryHint: .isDirectory)
        return AudioUnitPresetStore(root: container, additionalRoots: [real])
    }

    /// Whether this process runs inside the App Sandbox.
    public static var isSandboxed: Bool { ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil }

    /// The user's real home (not the container), from the password database.
    static var realHomeDirectory: URL {
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// `<root>/<Manufacturer>/<Name>/`.
    public func directory(manufacturer: String, name: String, root: URL? = nil) -> URL {
        (root ?? self.root)
            .appending(path: Self.sanitize(manufacturer), directoryHint: .isDirectory)
            .appending(path: Self.sanitize(name), directoryHint: .isDirectory)
    }

    /// Presets for a unit from every root, sorted by name (writable root wins on duplicates).
    public func presets(manufacturer: String, name: String) -> [AudioUnitUserPreset] {
        var seen = Set<String>()
        var result = [AudioUnitUserPreset]()
        for (index, base) in ([root] + additionalRoots).enumerated() {
            let dir = directory(manufacturer: manufacturer, name: name, root: base)
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for url in files where url.pathExtension.lowercased() == AUPresetFile.fileExtension {
                let presetName = url.deletingPathExtension().lastPathComponent
                guard seen.insert(presetName.lowercased()).inserted else { continue }
                result.append(AudioUnitUserPreset(name: presetName, url: url, isWritable: index == 0))
            }
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func presets(for host: AudioUnitHost) -> [AudioUnitUserPreset] {
        presets(manufacturer: host.manufacturerName, name: host.name)
    }

    /// Saves the unit's current state as a user preset (overwriting one with the same name).
    @discardableResult
    public func save(_ host: AudioUnitHost, as presetName: String) throws -> AudioUnitUserPreset {
        let dir = directory(manufacturer: host.manufacturerName, name: host.name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: Self.sanitize(presetName)).appendingPathExtension(AUPresetFile.fileExtension)
        try host.exportPreset(named: presetName, to: url)
        return AudioUnitUserPreset(name: presetName, url: url, isWritable: true)
    }

    /// Loads a user preset into the unit.
    public func load(_ preset: AudioUnitUserPreset, into host: AudioUnitHost) throws {
        try host.importPreset(from: preset.url)
    }

    /// Copies an external `.aupreset` (from an open panel) into the unit's user preset folder.
    @discardableResult
    public func install(presetAt url: URL, for host: AudioUnitHost) throws -> AudioUnitUserPreset {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let state = try AUPresetFile.state(from: data)
        try AUPresetFile.validate(state, for: host.componentID)
        let name = AUPresetFile.name(in: state, url: url)
        let dir = directory(manufacturer: host.manufacturerName, name: host.name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let destination = dir.appending(path: Self.sanitize(name)).appendingPathExtension(AUPresetFile.fileExtension)
        try data.write(to: destination, options: .atomic)
        return AudioUnitUserPreset(name: name, url: destination, isWritable: true)
    }

    /// Renames a writable user preset (file name and the `name` key).
    @discardableResult
    public func rename(_ preset: AudioUnitUserPreset, to newName: String) throws -> AudioUnitUserPreset {
        guard preset.isWritable else { throw AudioUnitHostError.invalidPreset(String(localized: "the preset is read-only")) }
        let state = try AUPresetFile.state(from: try Data(contentsOf: preset.url))
        let destination = preset.url.deletingLastPathComponent().appending(path: Self.sanitize(newName)).appendingPathExtension(AUPresetFile.fileExtension)
        try AUPresetFile.data(state: state, name: newName).write(to: destination, options: .atomic)
        if destination.standardizedFileURL != preset.url.standardizedFileURL { try FileManager.default.removeItem(at: preset.url) }
        return AudioUnitUserPreset(name: newName, url: destination, isWritable: true)
    }

    /// Deletes a writable user preset: moved to the Trash (recoverable) by default, removed outright otherwise.
    public func delete(_ preset: AudioUnitUserPreset, moveToTrash: Bool = true) throws {
        guard preset.isWritable else { throw AudioUnitHostError.invalidPreset(String(localized: "the preset is read-only")) }
        if moveToTrash {
            try FileManager.default.trashItem(at: preset.url, resultingItemURL: nil)
        } else {
            try FileManager.default.removeItem(at: preset.url)
        }
    }

    /// Replaces path separators and colons so names are valid single path components.
    static func sanitize(_ component: String) -> String {
        let cleaned = component.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Untitled" : cleaned
    }
}
