import Foundation
import SoniqueDSP

/// Audacity "Sample Data Import": text/CSV where each line holds one frame (one value per channel,
/// separated by commas, tabs, semicolons or spaces). Blank lines, `#`/`;` comments and a non-numeric
/// header line are skipped. Returns planar channels.
public enum SampleDataImport {
    public enum ParseError: Error, LocalizedError, Equatable {
        case notNumeric(line: Int, token: String)
        case inconsistentColumns(line: Int)
        case empty

        public var errorDescription: String? {
            switch self {
            case let .notNumeric(line, token): "Line \(line): “\(token)” is not a number."
            case let .inconsistentColumns(line): "Line \(line) has a different number of values than the first line."
            case .empty: "The file contains no sample values."
            }
        }
    }

    public static func parse(_ text: String) throws -> [[Float]] {
        var channels: [[Float]] = []
        var sawData = false
        let separators = CharacterSet(charactersIn: ",;\t ")
        for (index, raw) in text.split(whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            let tokens = line.components(separatedBy: separators).filter { !$0.isEmpty }
            let parsed = tokens.map { t in Float(t).flatMap { $0.isFinite ? $0 : nil } }
            if let bad = parsed.firstIndex(where: { $0 == nil }) {
                if !sawData { continue } // header row
                throw ParseError.notNumeric(line: index + 1, token: tokens[bad])
            }
            let values = parsed.compactMap { $0 }
            if values.isEmpty { continue }
            if !sawData {
                channels = [[Float]](repeating: [], count: values.count)
                sawData = true
            }
            guard values.count == channels.count else { throw ParseError.inconsistentColumns(line: index + 1) }
            for (c, v) in values.enumerated() { channels[c].append(v) }
        }
        guard sawData else { throw ParseError.empty }
        return channels
    }
}

/// Audacity Equalization curve presets:
/// `<equalizationeffect><curve name="…"><point f="…" d="…"/>…</curve></equalizationeffect>`.
/// Points map to `CurvePoint(x: frequency Hz, y: gain dB)`.
public enum AudacityEQCurves {
    public enum ParseError: Error, Equatable { case invalidXML(String), notEQCurves }

    public static func parse(_ xml: Data) throws -> [(name: String, points: [CurvePoint])] {
        let delegate = EQCurveParser()
        let parser = XMLParser(data: xml)
        parser.delegate = delegate
        guard parser.parse() else { throw ParseError.invalidXML(parser.parserError?.localizedDescription ?? "malformed") }
        guard delegate.sawRoot else { throw ParseError.notEQCurves }
        return delegate.curves
    }

    public static func export(_ curves: [(name: String, points: [CurvePoint])]) -> Data {
        var s = "<?xml version=\"1.0\" standalone=\"no\" ?>\n<equalizationeffect>\n"
        for c in curves {
            s += "\t<curve name=\"\(escape(c.name))\">\n"
            for p in c.points { s += "\t\t<point f=\"\(number(p.x))\" d=\"\(number(p.y))\"/>\n" }
            s += "\t</curve>\n"
        }
        s += "</equalizationeffect>\n"
        return Data(s.utf8)
    }

    static func number(_ v: Double) -> String {
        v == v.rounded() && abs(v) < 1e15 ? String(format: "%.1f", v) : String(format: "%.12g", v)
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}

private final class EQCurveParser: NSObject, XMLParserDelegate {
    var curves: [(name: String, points: [CurvePoint])] = []
    var sawRoot = false

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        switch name {
        case "equalizationeffect": sawRoot = true
        case "curve": curves.append((attributes["name"] ?? "Untitled", []))
        case "point":
            guard !curves.isEmpty, let f = attributes["f"].flatMap(Double.init), let d = attributes["d"].flatMap(Double.init), f.isFinite, d.isFinite else { return }
            curves[curves.count - 1].points.append(CurvePoint(x: f, y: d))
        default: break
        }
    }
}
