import Foundation

/// A Sonique Script file (`.sonique.js`).
///
/// The app declares the exported type `com.macloving.sonique.script` (conforming to
/// `public.javascript-source`, extension `sonique.js`) in its Info.plist and uses
/// `ScriptDocument.typeIdentifier` for open/save panels.
public struct ScriptDocument: Sendable, Hashable, Identifiable {
    /// Uniform type identifier of script files.
    public static let typeIdentifier = "com.macloving.sonique.script"
    /// Full file extension (the path extension alone is "js").
    public static let fileExtension = "sonique.js"

    public var id: String { url?.path ?? name }
    /// Display name (the file name without `.sonique.js`).
    public var name: String
    public var source: String
    /// Where the script was loaded from / last saved to.
    public var url: URL?

    public init(name: String, source: String, url: URL? = nil) {
        self.name = name
        self.source = source
        self.url = url
    }

    /// A new, untitled script with a short header.
    public static func untitled(_ name: String = "Untitled") -> ScriptDocument {
        ScriptDocument(name: name, source: "// \(name)\n// Sonique Script. See Help › Scripting Reference.\n\nconst project = sonique.project();\nconsole.log(`${project.tracks.length} track(s), ${project.duration.toFixed(2)} s`);\n")
    }

    /// Reads a script file (UTF-8; a UTF-8 BOM is ignored).
    public static func load(from url: URL) throws -> ScriptDocument {
        var text = try String(contentsOf: url, encoding: .utf8)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return ScriptDocument(name: displayName(for: url), source: text, url: url)
    }

    /// Writes the script as UTF-8. The file gets the `.sonique.js` extension if it has none.
    @discardableResult public mutating func save(to url: URL? = nil) throws -> URL {
        guard var target = url ?? self.url else { throw CocoaError(.fileNoSuchFile) }
        if !target.lastPathComponent.hasSuffix("." + Self.fileExtension) {
            target = target.pathExtension == "js" ? target : target.appendingPathExtension(Self.fileExtension)
        }
        try Data(source.utf8).write(to: target, options: .atomic)
        self.url = target
        name = Self.displayName(for: target)
        return target
    }

    /// "Batch cleanup.sonique.js" → "Batch cleanup".
    public static func displayName(for url: URL) -> String {
        let file = url.lastPathComponent
        if file.hasSuffix("." + fileExtension) { return String(file.dropLast(fileExtension.count + 1)) }
        return url.deletingPathExtension().lastPathComponent
    }

    /// Whether `url` looks like a Sonique Script file.
    public static func isScriptFile(_ url: URL) -> Bool {
        url.lastPathComponent.hasSuffix("." + fileExtension)
    }
}
