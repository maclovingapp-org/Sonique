import Foundation
import Testing
@testable import SoniqueScripting

@MainActor @Suite struct ReferenceTests {
    /// `<repo>/Docs/Scripting.md`, found relative to this source file.
    static var docsURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Docs/Scripting.md")
    }

    @Test func docsMatchStructuredReference() throws {
        let markdown = ScriptReference.standard.markdown()
        if ProcessInfo.processInfo.environment["SONIQUE_WRITE_DOCS"] == "1" {
            try FileManager.default.createDirectory(at: Self.docsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try markdown.write(to: Self.docsURL, atomically: true, encoding: .utf8)
        }
        let onDisk = try String(contentsOf: Self.docsURL, encoding: .utf8)
        #expect(onDisk == markdown, "Docs/Scripting.md is stale: run SONIQUE_WRITE_DOCS=1 swift test --filter ReferenceTests")
    }

    @Test func everyExampleInTheReferenceParses() {
        for section in ScriptReference.standard.sections {
            for entry in section.entries {
                if let example = entry.example {
                    #expect(ScriptRuntime.checkSyntax(example, name: entry.signature) == nil, "\(entry.signature)")
                }
            }
        }
    }

    @Test func everyAPIMemberIsDocumented() async throws {
        let rt = ScriptRuntime(host: MockHost())
        let members = try await rt.run("""
        const out = [];
        for (const k of Object.keys(sonique)) {
            const v = sonique[k];
            if (v && typeof v === "object" && k !== "core") { for (const m of Object.keys(v)) out.push(`sonique.${k}.${m}`); }
            else out.push(`sonique.${k}`);
        }
        out;
        """)
        let signatures = ScriptReference.standard.sections.flatMap(\.entries).map(\.signature)
        let names = try #require(members.arrayValue).compactMap(\.stringValue)
        #expect(names.count > 20)
        for name in names {
            #expect(signatures.contains { $0 == name || $0.hasPrefix(name + "(") }, "\(name) is not in the Script Reference")
        }
    }

    @Test func searchFindsEntries() {
        let hits = ScriptReference.standard.search("float32")
        #expect(hits.contains { $0.entry.signature.hasPrefix("sonique.samples.read") })
        #expect(ScriptReference.standard.search("  ").isEmpty)
        let md = ScriptReference.standard.markdown()
        #expect(md.contains("`select.range`"))
        #expect(md.contains("`High-passFilter`"))
        #expect(md.contains("Batch podcast cleanup"))
    }
}
