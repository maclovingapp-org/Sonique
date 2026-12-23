import Foundation

/// Reads and writes `.aupreset` files: an XML property list of the unit's `fullState`
/// (keys `type`, `subtype`, `manufacturer`, `version`, `name`, `data`, …), the format Logic,
/// GarageBand, AU Lab and the AU validation tools share.
public enum AUPresetFile {
    public static let fileExtension = "aupreset"

    /// Serializes a unit state as an `.aupreset` XML plist, stamping `name`.
    public static func data(state: [String: Any], name: String) throws(AudioUnitHostError) -> Data {
        var state = state
        state["name"] = name
        guard PropertyListSerialization.propertyList(state, isValidFor: .xml) else {
            throw .invalidPreset("state is not a property list")
        }
        do {
            return try PropertyListSerialization.data(fromPropertyList: state, format: .xml, options: 0)
        } catch {
            throw .invalidPreset(error.localizedDescription)
        }
    }

    /// Parses an `.aupreset` (XML or binary plist) into a state dictionary.
    public static func state(from data: Data) throws(AudioUnitHostError) -> [String: Any] {
        try AudioUnitHost.decodeState(data)
    }

    /// The component a preset was saved from, when the file records it.
    public static func componentID(in state: [String: Any]) -> AudioUnitComponentID? {
        guard let type = code(state["type"]), let subtype = code(state["subtype"]), let manufacturer = code(state["manufacturer"]) else { return nil }
        return AudioUnitComponentID(type: type, subtype: subtype, manufacturer: manufacturer)
    }

    /// The preset's display name (`name` key, else the file name).
    public static func name(in state: [String: Any], url: URL? = nil) -> String {
        (state["name"] as? String) ?? url?.deletingPathExtension().lastPathComponent ?? String(localized: "Untitled")
    }

    /// Checks the preset belongs to `id` (files without codes are accepted).
    static func validate(_ state: [String: Any], for id: AudioUnitComponentID) throws(AudioUnitHostError) {
        guard let recorded = componentID(in: state) else { return }
        guard recorded == id else {
            throw .invalidPreset(String(localized: "it was saved by \(recorded.rawValue), not \(id.rawValue)"))
        }
    }

    private static func code(_ value: Any?) -> UInt32? {
        switch value {
        case let n as NSNumber: UInt32(truncatingIfNeeded: n.int64Value)
        case let s as String where s.utf8.count == 4: FourCharCode.make(s)
        default: nil
        }
    }
}

extension AudioUnitHost {
    /// Writes the unit's current `fullState` as an `.aupreset` at `url` (e.g. from an NSSavePanel).
    public func exportPreset(named name: String, to url: URL) throws {
        guard let state = audioUnit.fullState else { throw AudioUnitHostError.invalidPreset("the unit has no state") }
        let data = try AUPresetFile.data(state: state, name: name)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try data.write(to: url, options: .atomic)
    }

    /// Loads an `.aupreset` from `url` (e.g. from an NSOpenPanel) into the unit; returns its name.
    @discardableResult
    public func importPreset(from url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let state = try AUPresetFile.state(from: try Data(contentsOf: url))
        try AUPresetFile.validate(state, for: componentID)
        audioUnit.fullState = state
        let name = AUPresetFile.name(in: state, url: url)
        PluginsLog.presets.info("Loaded preset \(name, privacy: .public) into \(self.componentID.rawValue, privacy: .public)")
        return name
    }
}
