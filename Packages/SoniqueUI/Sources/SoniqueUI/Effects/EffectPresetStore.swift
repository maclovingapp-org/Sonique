import Foundation
import SoniqueDSP

/// User presets per effect, stored as JSON in Application Support/Sonique/Presets/<effect>.json.
@MainActor
@Observable
public final class EffectPresetStore {
    public static let shared = EffectPresetStore()
    private var cache: [String: [EffectPreset]] = [:]
    /// Last settings used per effect ("Use Last Settings").
    public private(set) var lastUsed: [String: EffectParameters] = [:]
    private let directory: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        directory = base.appending(path: "Sonique/Presets")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: directory.appending(path: "_last.json")), let l = try? JSONDecoder().decode([String: EffectParameters].self, from: d) {
            lastUsed = l
        }
    }

    private func url(_ effectID: String) -> URL { directory.appending(path: "\(effectID).json") }

    public func userPresets(for effectID: String) -> [EffectPreset] {
        if let c = cache[effectID] { return c }
        let p = (try? Data(contentsOf: url(effectID))).flatMap { try? JSONDecoder().decode([EffectPreset].self, from: $0) } ?? []
        cache[effectID] = p
        return p
    }

    public func save(_ preset: EffectPreset, for effectID: String) {
        var list = userPresets(for: effectID).filter { $0.name != preset.name }
        var p = preset
        p.isFactory = false
        list.append(p)
        list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        write(list, effectID)
    }

    public func delete(named name: String, for effectID: String) {
        write(userPresets(for: effectID).filter { $0.name != name }, effectID)
    }

    private func write(_ list: [EffectPreset], _ effectID: String) {
        cache[effectID] = list
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(list).write(to: url(effectID), options: .atomic)
    }

    public func remember(_ params: EffectParameters, for effectID: String) {
        lastUsed[effectID] = params
        try? JSONEncoder().encode(lastUsed).write(to: directory.appending(path: "_last.json"), options: .atomic)
    }

    /// Exports presets as a portable JSON file.
    public func export(_ presets: [EffectPreset], effectID: String, to url: URL) throws {
        struct File: Codable { var effectID: String; var presets: [EffectPreset] }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(File(effectID: effectID, presets: presets)).write(to: url, options: .atomic)
    }

    /// Imports presets from a JSON file written by `export`. Returns how many were added.
    @discardableResult
    public func importPresets(from url: URL, effectID: String) throws -> Int {
        struct File: Codable { var effectID: String; var presets: [EffectPreset] }
        let f = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        for p in f.presets { save(p, for: effectID) }
        return f.presets.count
    }
}
