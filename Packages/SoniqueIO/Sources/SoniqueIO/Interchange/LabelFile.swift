import Foundation
import SoniqueCore

/// A label read from an Audacity label file.
public struct ParsedLabel: Sendable, Hashable {
    public var start: Double
    public var end: Double
    public var text: String
    public var lowHz: Double?
    public var highHz: Double?

    public init(start: Double, end: Double, text: String, lowHz: Double? = nil, highHz: Double? = nil) {
        self.start = start
        self.end = max(end, start)
        self.text = text
        self.lowHz = lowHz
        self.highHz = highHz
    }

    /// A Core `Label` with a fresh ID.
    public var label: Label {
        var l = Label(start: start, end: end, text: text)
        l.lowHz = lowHz
        l.highHz = highHz
        return l
    }
}

/// Audacity label track text files: `start<TAB>end<TAB>title` lines, optionally followed by
/// `\<TAB>lowHz<TAB>highHz` spectral lines (frequency −1 = undefined). Point labels have start == end.
public enum LabelFile {
    public static func parse(_ text: String) -> [ParsedLabel] {
        var out: [ParsedLabel] = []
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        for raw in lines {
            let line = String(raw)
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            if line.hasPrefix("\\") {
                // Spectral continuation of the previous label; only the first such line is meaningful.
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard fields.count >= 3, var last = out.popLast() else { continue }
                if last.lowHz == nil && last.highHz == nil, let f0 = number(fields[1]), let f1 = number(fields[2]) {
                    last.lowHz = f0 < 0 ? nil : f0
                    last.highHz = f1 < 0 ? nil : f1
                }
                out.append(last)
                continue
            }
            // Tabs delimit; other whitespace may be part of the title.
            var fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            if fields.count == 1 {
                // Very old files separated start and title with a space.
                fields = line.split(separator: " ", maxSplits: 1).map(String.init)
            }
            guard let first = fields.first, let t0 = number(first) else { continue }
            var t1 = t0
            var title = ""
            if fields.count >= 2 {
                if let v = number(fields[1]) {
                    t1 = v
                    title = fields.count >= 3 ? fields[2] : ""
                } else {
                    title = fields.dropFirst().joined(separator: "\t")
                }
            }
            out.append(ParsedLabel(start: t0, end: t1, text: title))
        }
        return out
    }

    /// Locale-independent number parsing ("1.5" or "1,5").
    static func number(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard let v = Double(t) ?? Double(t.replacingOccurrences(of: ",", with: ".")) else { return nil }
        // "nan", "inf" and absurd times parse as numbers, but a project holding one can't be saved or drawn.
        return abs(v) <= 1e9 ? v : nil
    }

    /// Formats like Audacity: six decimals, tab-separated, spectral line when frequencies are set.
    public static func export(_ labels: [Label]) -> String {
        var out = ""
        for l in labels.sorted(by: { $0.start < $1.start }) {
            out += "\(format(l.start))\t\(format(l.end))\t\(l.text)\n"
            if l.lowHz != nil || l.highHz != nil {
                out += "\\\t\(format(l.lowHz ?? -1))\t\(format(l.highHz ?? -1))\n"
            }
        }
        return out
    }

    static func format(_ v: Double) -> String { String(format: "%.6f", v) }

    /// Parses a label file at `url` (UTF-8, falling back to Latin-1).
    public static func read(from url: URL) throws -> [ParsedLabel] {
        let data = try Data(contentsOf: url)
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        return parse(text)
    }
}

/// Podcasting 2.0 JSON chapters (`application/json+chapters`, version 1.2.0).
public enum ChapterExport {
    public static func podcastJSON(_ chapters: [ChapterMark], title: String?) -> Data {
        var root: [String: Any] = ["version": "1.2.0"]
        if let title, !title.isEmpty { root["title"] = title }
        root["chapters"] = chapters.sorted { $0.start < $1.start }.map { c -> [String: Any] in
            var d: [String: Any] = ["startTime": rounded(c.start), "title": c.title]
            if c.end > c.start { d["endTime"] = rounded(c.end) }
            return d
        }
        return (try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    private static func rounded(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
}
