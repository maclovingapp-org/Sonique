import Foundation

/// An example script shipped in the package resources (Scripting ▸ Examples).
public struct ExampleScript: Sendable, Hashable, Identifiable {
    public var id: String { fileName }
    /// Resource file name, e.g. "normalize-each-clip.sonique.js".
    public var fileName: String
    /// From the `// @name` header.
    public var name: String
    /// From the `// @description` header.
    public var summary: String
    public var source: String

    /// The script as an (unsaved) document.
    public var document: ScriptDocument { ScriptDocument(name: name, source: source) }
}

/// The bundled example scripts.
public enum ExampleScripts {
    /// Every example, sorted by the numeric prefix of its file name.
    public static let all: [ExampleScript] = load()

    public static func example(named name: String) -> ExampleScript? { all.first { $0.name == name } }

    private static func load() -> [ExampleScript] {
        guard let folder = Bundle.module.url(forResource: "Examples", withExtension: nil),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return files
            .filter { ScriptDocument.isScriptFile($0) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap { url in
                guard let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                return ExampleScript(
                    fileName: url.lastPathComponent,
                    name: header("name", in: source) ?? ScriptDocument.displayName(for: url),
                    summary: header("description", in: source) ?? "",
                    source: source
                )
            }
    }

    /// Value of a `// @key value` line in the leading comment block.
    static func header(_ key: String, in source: String) -> String? {
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("//") else { break }
            let body = t.dropFirst(2).trimmingCharacters(in: .whitespaces)
            if body.hasPrefix("@" + key + " ") { return String(body.dropFirst(key.count + 2)).trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }
}
