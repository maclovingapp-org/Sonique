import Foundation

extension DynamicsKit {
    /// A named equalization curve of (Hz, dB) points — the unit Audacity stores in
    /// `EQCurves.xml`. `SoniqueIO` imports/exports these with `parseAudacityXML` and
    /// `audacityXML`.
    public struct FilterCurve: Codable, Sendable, Hashable, Identifiable {
        public var id: String { name }
        public var name: String
        /// `x` = frequency in Hz, `y` = gain in dB.
        public var points: [CurvePoint]

        public init(name: String, points: [CurvePoint]) {
            self.name = name
            self.points = points
        }

        /// How gains between two points are joined.
        public enum Interpolation: Int, Sendable, CaseIterable, Codable {
            case linear, cosine, cubic
        }

        /// Gain in dB at `frequency`. Outside the first/last point the curve stays flat.
        /// - Parameter logFrequency: interpolate against log(f) (Audacity's default) or f.
        public func gainDB(at frequency: Double, logFrequency: Bool = true, interpolation: Interpolation = .linear) -> Double {
            let pts = sortedPoints(logFrequency: logFrequency)
            return FilterCurve.evaluate(pts, at: frequency, logFrequency: logFrequency, interpolation: interpolation)
        }

        /// Points sorted by frequency (non-positive frequencies dropped in log mode).
        func sortedPoints(logFrequency: Bool) -> [CurvePoint] {
            points.filter { !logFrequency || $0.x > 0 }.sorted { $0.x < $1.x }
        }

        static func evaluate(_ pts: [CurvePoint], at frequency: Double, logFrequency: Bool, interpolation: Interpolation) -> Double {
            guard let first = pts.first, let last = pts.last else { return 0 }
            if frequency <= first.x { return first.y }
            if frequency >= last.x { return last.y }
            func coord(_ f: Double) -> Double { logFrequency ? log(max(f, 1e-9)) : f }
            // Binary search for the segment.
            var lo = 0, hi = pts.count - 1
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if pts[mid].x <= frequency { lo = mid } else { hi = mid }
            }
            let x0 = coord(pts[lo].x), x1 = coord(pts[hi].x)
            let y0 = pts[lo].y, y1 = pts[hi].y
            guard x1 > x0 else { return y1 }
            let t = (coord(frequency) - x0) / (x1 - x0)
            switch interpolation {
            case .linear:
                return y0 + (y1 - y0) * t
            case .cosine:
                return y0 + (y1 - y0) * (1 - cos(Double.pi * t)) / 2
            case .cubic:
                // Catmull-Rom with end tangents from neighbouring segments.
                let ym1 = lo > 0 ? pts[lo - 1].y : y0 - (y1 - y0)
                let y2 = hi + 1 < pts.count ? pts[hi + 1].y : y1 + (y1 - y0)
                let t2 = t * t, t3 = t2 * t
                return 0.5 * ((2 * y0) + (-ym1 + y1) * t + (2 * ym1 - 5 * y0 + 4 * y1 - y2) * t2 + (-ym1 + 3 * y0 - 3 * y1 + y2) * t3)
            }
        }

        // MARK: Audacity XML

        /// Parses Audacity's `EQCurves.xml` / exported curve files.
        public static func parseAudacityXML(_ data: Data) throws -> [FilterCurve] {
            let parser = XMLParser(data: data)
            let delegate = CurveXMLDelegate()
            parser.delegate = delegate
            guard parser.parse() else {
                throw parser.parserError ?? CocoaError(.fileReadCorruptFile)
            }
            return delegate.curves
        }

        /// Serializes curves in Audacity's `<equalizationeffect>` format.
        public static func audacityXML(_ curves: [FilterCurve]) -> String {
            func esc(_ s: String) -> String {
                s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
                    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            }
            var out = "<?xml version=\"1.0\" standalone=\"no\" ?>\n<equalizationeffect>\n"
            for c in curves {
                out += "\t<curve name=\"\(esc(c.name))\">\n"
                for p in c.points {
                    out += "\t\t<point f=\"\(String(format: "%.12f", p.x))\" d=\"\(String(format: "%.12f", p.y))\"/>\n"
                }
                out += "\t</curve>\n"
            }
            out += "</equalizationeffect>\n"
            return out
        }

        // MARK: Factory curves

        /// Audacity's bundled curves (shapes reproduced from its EQ defaults).
        public static let factoryCurves: [FilterCurve] = [
            FilterCurve(name: "100Hz Rumble", pairs: [(20, -80), (49.2, -33.1), (54.2, -29.6), (88, -6.9), (95.9, -4.5), (108, 0), (20_000, 0)]),
            FilterCurve(name: "AM Radio", pairs: [(20, -63.7), (30, -55.6), (50, -40), (100, -21), (200, -8), (400, -1), (600, 0),
                                                  (3000, 0), (4000, -6), (5000, -18), (7000, -40), (10_000, -60), (20_000, -63.7)]),
            FilterCurve(name: "Bass Boost", pairs: [(20, 9), (100, 9), (500, 0), (20_000, 0)]),
            FilterCurve(name: "Bass Cut", pairs: [(20, -30), (50, -20), (100, -8), (200, -2), (300, 0), (20_000, 0)]),
            FilterCurve(name: "Low rolloff for speech", pairs: [(20, -40), (50, -20), (100, -8), (160, -2), (200, 0), (20_000, 0)]),
            FilterCurve(name: "RIAA", points: riaaPlaybackPoints()),
            FilterCurve(name: "Telephone", pairs: [(20, -50), (150, -30), (250, -6), (300, 0), (3000, 0), (3400, -3), (4000, -20),
                                                   (6000, -50), (20_000, -60)]),
            FilterCurve(name: "Treble Boost", pairs: [(20, 0), (1000, 0), (4000, 6), (8000, 9), (20_000, 9)]),
            FilterCurve(name: "Treble Cut", pairs: [(20, 0), (1000, 0), (4000, -6), (8000, -15), (20_000, -30)]),
            FilterCurve(name: "Walkie-talkie", pairs: [(20, -60), (300, -40), (500, -10), (800, 0), (2000, 0), (2600, -10),
                                                       (3500, -40), (20_000, -60)]),
        ]

        init(name: String, pairs: [(Double, Double)]) {
            self.init(name: name, points: pairs.map { CurvePoint(x: $0.0, y: $0.1) })
        }

        /// RIAA playback (de-emphasis) curve from the 3180/318/75 µs time constants,
        /// normalized to 0 dB at 1 kHz.
        static func riaaPlaybackPoints() -> [CurvePoint] {
            func db(_ f: Double) -> Double {
                let w = 2 * Double.pi * f
                let t1 = 3180e-6, t2 = 318e-6, t3 = 75e-6
                let num = 1 + pow(w * t2, 2)
                let den = (1 + pow(w * t1, 2)) * (1 + pow(w * t3, 2))
                return 10 * log10(num / den)
            }
            let ref = db(1000)
            return (0...30).map { i in
                let f = 20 * pow(1000.0, Double(i) / 30)
                return CurvePoint(x: f, y: db(f) - ref)
            }
        }
    }
}

/// SAX delegate for Audacity's EQ curve XML.
private final class CurveXMLDelegate: NSObject, XMLParserDelegate {
    var curves: [DynamicsKit.FilterCurve] = []
    private var current: DynamicsKit.FilterCurve?

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "curve":
            current = DynamicsKit.FilterCurve(name: attributeDict["name"] ?? "Untitled", points: [])
        case "point":
            if let f = attributeDict["f"].flatMap(Double.init), let d = attributeDict["d"].flatMap(Double.init) {
                current?.points.append(CurvePoint(x: f, y: d))
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "curve", let c = current {
            curves.append(c)
            current = nil
        }
    }
}
