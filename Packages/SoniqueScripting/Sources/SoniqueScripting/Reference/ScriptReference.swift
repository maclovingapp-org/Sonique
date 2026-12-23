import Foundation

/// The Sonique Script reference as structured content: the in-app Script Reference sheet renders
/// it directly, and `markdown()` produces `Docs/Scripting.md` (a test keeps the two identical).
public struct ScriptReference: Sendable, Hashable {
    /// A documented function, property or concept.
    public struct Entry: Sendable, Hashable, Identifiable {
        public var id: String { signature }
        /// e.g. `sonique.select(start, end, trackIds?)`.
        public var signature: String
        public var summary: String
        public var parameters: [Parameter]
        public var returns: String?
        /// Runnable JavaScript.
        public var example: String?

        public init(_ signature: String, _ summary: String, parameters: [Parameter] = [], returns: String? = nil, example: String? = nil) {
            self.signature = signature
            self.summary = summary
            self.parameters = parameters
            self.returns = returns
            self.example = example
        }
    }

    public struct Parameter: Sendable, Hashable {
        public var name: String
        public var description: String

        public init(_ name: String, _ description: String) {
            self.name = name
            self.description = description
        }
    }

    /// A simple table (command lists, option keys, mappings).
    public struct Table: Sendable, Hashable {
        public var headers: [String]
        public var rows: [[String]]

        public init(headers: [String], rows: [[String]]) {
            self.headers = headers
            self.rows = rows
        }
    }

    public struct Section: Sendable, Hashable, Identifiable {
        /// Anchor id, e.g. "samples".
        public var id: String
        public var title: String
        /// Markdown paragraphs shown before the entries.
        public var overview: String
        public var entries: [Entry]
        public var tables: [Table]

        public init(id: String, title: String, overview: String, entries: [Entry] = [], tables: [Table] = []) {
            self.id = id
            self.title = title
            self.overview = overview
            self.entries = entries
            self.tables = tables
        }
    }

    public var title: String
    public var introduction: String
    public var sections: [Section]

    /// The complete reference.
    public static let standard = ScriptReference(
        title: "Sonique Script Reference",
        introduction: """
        Sonique Script is JavaScript (JavaScriptCore, modern ECMAScript) with a `sonique` object that drives \
        everything Sonique can do: selections, every effect, generator and analyzer, labels, tracks, export, \
        and direct sample access through `Float32Array`s. It replaces Audacity's Nyquist Prompt and \
        mod-script-pipe. Open **Scripting ▸ Console** to try lines interactively, or **Scripting ▸ Run Script…** \
        to run a `.sonique.js` file. Everything a script does is undoable, one step per command.
        """,
        sections: apiSections + referenceSections
    )

    /// Entries whose signature, summary, return description or section title contains `query` (case-insensitive).
    public func search(_ query: String) -> [(section: Section, entry: Entry)] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return sections.flatMap { section in
            section.entries
                .filter { e in
                    [e.signature, e.summary, e.returns ?? "", section.title].contains { $0.localizedCaseInsensitiveContains(q) }
                }
                .map { (section, $0) }
        }
    }

    // MARK: Markdown

    /// The reference as a Markdown document (`Docs/Scripting.md`).
    public func markdown() -> String {
        var out = "<!-- Generated from ScriptReference.standard (Packages/SoniqueScripting). Do not edit by hand: -->\n"
        out += "<!-- run `SONIQUE_WRITE_DOCS=1 swift test --filter ReferenceTests` in Packages/SoniqueScripting. -->\n\n"
        out += "# \(title)\n\n\(introduction)\n\n## Contents\n\n"
        for s in sections { out += "- [\(s.title)](#\(s.id))\n" }
        for s in sections {
            out += "\n<a id=\"\(s.id)\"></a>\n\n## \(s.title)\n\n"
            if !s.overview.isEmpty { out += s.overview + "\n" }
            for e in s.entries { out += "\n" + Self.markdown(e) }
            for t in s.tables { out += "\n" + Self.markdown(t) }
        }
        return out
    }

    static func markdown(_ e: Entry) -> String {
        var out = "### `\(e.signature)`\n\n\(e.summary)\n"
        if !e.parameters.isEmpty {
            out += "\n**Parameters**\n\n"
            for p in e.parameters { out += "- `\(p.name)`: \(p.description)\n" }
        }
        if let r = e.returns { out += "\n**Returns** \(r)\n" }
        if let ex = e.example { out += "\n```js\n\(ex)\n```\n" }
        return out
    }

    static func markdown(_ t: Table) -> String {
        func row(_ cells: [String]) -> String {
            "| " + cells.map { $0.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }.joined(separator: " | ") + " |\n"
        }
        return row(t.headers) + row(t.headers.map { _ in "---" }) + t.rows.map(row).joined()
    }
}
