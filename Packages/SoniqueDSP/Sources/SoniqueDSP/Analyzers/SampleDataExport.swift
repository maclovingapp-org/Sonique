import Foundation

extension MeasureKit {
    /// Tools ▸ Sample Data Export (Audacity 3.7 sample-data-export.ny). The text arrives in
    /// the report's `exportText`; the host saves it with the extension of `outputFormat`.
    static let sampleDataExportDescriptor = EffectDescriptor(
        id: "sonique.sampleDataExport",
        name: "Sample Data Export",
        category: .analyzer,
        kind: .analyzer,
        summary: "Exports sample values as text, CSV or an HTML table.",
        params: [
            ParamSpec("limit", "Limit output to first", .integer(min: 1, max: 1_000_000, default: 100, unit: .samples)),
            ParamSpec("scale", "Measurement scale", .choice(options: ["dB", "Linear"], default: 1)),
            ParamSpec("dataFormat", "File data format", .choice(options: ["Sample List", "Indexed List", "Time Indexed"], default: 0)),
            ParamSpec("header", "Include header information", .choice(options: ["None", "Minimal", "Standard", "All"], default: 2)),
            ParamSpec("headerText", "Optional header text", .text(default: "")),
            ParamSpec("channelLayout", "Channel layout for stereo", .choice(options: ["L-R on Same Line", "Alternate Lines", "L Channel First"], default: 0)),
            ParamSpec("messages", "Show messages", .choice(options: ["Yes", "Errors Only", "None"], default: 0)),
            ParamSpec("outputFormat", "Output format", .choice(options: SampleDataExport.OutputFormat.names, default: 0)),
        ],
        offline: { p in
            SampleDataExportAnalyzer(options: SampleDataExport.Options(
                limit: max(p.int("limit", 100), 1), decibels: p.int("scale", 1) == 0,
                dataFormat: SampleDataExport.DataFormat(rawValue: p.int("dataFormat")) ?? .sampleList,
                header: SampleDataExport.Header(rawValue: p.int("header", 2)) ?? .standard, headerText: p.text("headerText"),
                layout: SampleDataExport.Layout(rawValue: p.int("channelLayout")) ?? .sameLine,
                messages: p.int("messages"), output: SampleDataExport.OutputFormat(rawValue: p.int("outputFormat")) ?? .text))
        })

    /// Formatting engine for Sample Data Export.
    public enum SampleDataExport {
        public enum DataFormat: Int, Sendable { case sampleList, indexed, timeIndexed }
        public enum Header: Int, Sendable { case none, minimal, standard, all }
        public enum Layout: Int, Sendable { case sameLine, alternate, leftFirst }
        public enum OutputFormat: Int, CaseIterable, Sendable {
            case text, csv, html
            public static let names = ["Text (txt)", "Comma separated (csv)", "Web page (html)"]
            /// File name extension.
            public var fileExtension: String { ["txt", "csv", "html"][rawValue] }
        }

        public struct Options: Sendable {
            public var limit: Int
            public var decibels: Bool
            public var dataFormat: DataFormat
            public var header: Header
            public var headerText: String
            public var layout: Layout
            /// 0 = yes, 1 = errors only, 2 = none.
            public var messages: Int
            public var output: OutputFormat

            public init(limit: Int = 100, decibels: Bool = false, dataFormat: DataFormat = .sampleList, header: Header = .standard, headerText: String = "", layout: Layout = .sameLine, messages: Int = 0, output: OutputFormat = .text) {
                self.limit = limit
                self.decibels = decibels
                self.dataFormat = dataFormat
                self.header = header
                self.headerText = headerText
                self.layout = layout
                self.messages = messages
                self.output = output
            }
        }

        /// Formats one sample value (linear with 6 decimals, or dBFS of its magnitude).
        public static func format(_ v: Float, decibels: Bool) -> String {
            guard decibels else { return String(format: "%.6f", Double(v)) }
            let db = Decibels.fromLinear(Double(abs(v)))
            return db.isFinite ? String(format: "%.4f", db) : "-inf"
        }

        /// Renders `channels` (already limited to the exported samples) as txt, csv or html.
        public static func render(_ channels: [[Float]], sampleRate: Double, options o: Options) -> String {
            let n = channels.map(\.count).min() ?? 0
            let names = channels.count == 2 ? ["L", "R"] : (channels.count == 1 ? ["Value"] : (1...max(channels.count, 1)).map { "Ch\($0)" })
            var columns = [String]()
            switch o.dataFormat {
            case .sampleList: break
            case .indexed: columns.append("Sample")
            case .timeIndexed: columns.append("Time (s)")
            }
            func key(_ i: Int) -> [String] {
                switch o.dataFormat {
                case .sampleList: []
                case .indexed: [String(i + 1)]
                case .timeIndexed: [String(format: "%.6f", Double(i) / sampleRate)]
                }
            }
            var rows = [[String]]()
            rows.reserveCapacity(n * max(channels.count, 1))
            if channels.count <= 1 || o.layout == .sameLine {
                columns += names
                for i in 0..<n { rows.append(key(i) + channels.map { format($0[i], decibels: o.decibels) }) }
            } else {
                columns += ["Channel", "Value"]
                if o.layout == .alternate {
                    for i in 0..<n { for (c, ch) in channels.enumerated() { rows.append(key(i) + [names[c], format(ch[i], decibels: o.decibels)]) } }
                } else {
                    for (c, ch) in channels.enumerated() { for i in 0..<n { rows.append(key(i) + [names[c], format(ch[i], decibels: o.decibels)]) } }
                }
            }
            let header = headerLines(channels, sampleRate: sampleRate, options: o)
            switch o.output {
            case .text:
                var s = header.map { $0 + "\n" }.joined()
                if !header.isEmpty { s += "\n" + columns.joined(separator: "\t") + "\n" }
                for r in rows { s += r.joined(separator: "\t") + "\n" }
                return s
            case .csv:
                var s = header.map { csvField($0) + "\n" }.joined()
                if !header.isEmpty { s += columns.map(csvField).joined(separator: ",") + "\n" }
                for r in rows { s += r.joined(separator: ",") + "\n" }
                return s
            case .html:
                var s = "<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n<title>Sample Data Export</title>\n</head>\n<body>\n<h1>Sample Data Export</h1>\n"
                for line in header { s += "<p>\(htmlEscape(line))</p>\n" }
                s += "<table>\n<thead><tr>" + columns.map { "<th>\(htmlEscape($0))</th>" }.joined() + "</tr></thead>\n<tbody>\n"
                for r in rows { s += "<tr>" + r.map { "<td>\($0)</td>" }.joined() + "</tr>\n" }
                s += "</tbody>\n</table>\n</body>\n</html>\n"
                return s
            }
        }

        /// Header lines for the chosen detail level (statistics describe the exported samples).
        static func headerLines(_ channels: [[Float]], sampleRate: Double, options o: Options) -> [String] {
            guard o.header != .none else { return [] }
            let n = channels.map(\.count).min() ?? 0
            var lines = [String]()
            if !o.headerText.isEmpty { lines.append(o.headerText) }
            lines.append(String(format: "Sample Rate: %.0f Hz. Sample values on %@ scale.", sampleRate, o.decibels ? "dB" : "linear"))
            lines.append(String(format: "Length processed: %d samples, %.5f seconds.", n, Double(n) / sampleRate))
            guard o.header != .minimal else { return lines }
            let all = channels.flatMap { $0.prefix(n) }
            let peak = VectorOps.peak(all, all.count)
            lines.append(channels.count == 2 ? "2 channels (stereo)." : "\(channels.count) channel\(channels.count == 1 ? "" : "s").")
            lines.append(String(format: "Peak amplitude: %.6f (linear), %@.", Double(peak), formatDB(Double(Decibels.fromLinear(peak)), decimals: 4)))
            guard o.header == .all else { return lines }
            let rms = VectorOps.rms(all, all.count)
            lines.append(String(format: "RMS (unweighted): %.6f (linear), %@.", Double(rms), formatDB(Double(Decibels.fromLinear(rms)), decimals: 4)))
            for (c, ch) in channels.enumerated() {
                let dc = VectorOps.mean(ch, n)
                lines.append(String(format: "DC offset (channel %d): %.6f (linear).", c + 1, Double(dc)))
            }
            return lines
        }

        static func csvField(_ s: String) -> String {
            s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
        }

        static func htmlEscape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
    }

    final class SampleDataExportAnalyzer: Analyzer {
        private let options: SampleDataExport.Options
        private var captured: [[Float]] = []

        init(options: SampleDataExport.Options) { self.options = options }

        override func start() throws {
            captured = Array(repeating: [], count: channelCount)
            for i in captured.indices { captured[i].reserveCapacity(min(options.limit, Int(totalFrames))) }
        }

        override func consume(_ chunk: AudioChunk) {
            for c in 0..<min(captured.count, chunk.channels.count) {
                let room = options.limit - captured[c].count
                guard room > 0 else { continue }
                captured[c].append(contentsOf: chunk.channels[c].prefix(min(room, chunk.frameCount)))
            }
        }

        override func makeReport() -> AnalysisReport {
            let text = SampleDataExport.render(captured, sampleRate: sampleRate, options: options)
            let n = captured.map(\.count).min() ?? 0
            var lines = [AnalysisReport.Line]()
            if n == 0 && options.messages < 2 {
                lines.append(.init("Error", "No audio was selected."))
            } else if options.messages == 0 {
                lines.append(.init("Samples exported", "\(n) per channel"))
                lines.append(.init("Format", options.output.fileExtension))
            }
            return AnalysisReport(title: "Sample Data Export", lines: lines, exportText: text)
        }
    }
}
