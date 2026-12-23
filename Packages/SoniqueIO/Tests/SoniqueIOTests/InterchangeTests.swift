import Foundation
import SoniqueCore
import SoniqueDSP
import Testing
@testable import SoniqueIO

@Suite struct InterchangeTests {
    /// A label file exactly as Audacity 3.x exports it (six decimals, spectral continuation lines).
    static let audacityLabels = """
    0.000000\t0.000000\tIntro
    1.500000\t3.250000\tVerse one
    \\\t200.000000\t4000.000000
    4.000000\t4.000000\tMarker with  spaces
    5.125000\t7.000000\t
    8.000000\t9.000000\tLow only
    \\\t-1.000000\t800.000000

    """

    @Test func parsesAudacityLabelFile() {
        let labels = LabelFile.parse(Self.audacityLabels)
        #expect(labels.count == 5)
        #expect(labels[0] == ParsedLabel(start: 0, end: 0, text: "Intro"))
        #expect(labels[1] == ParsedLabel(start: 1.5, end: 3.25, text: "Verse one", lowHz: 200, highHz: 4000))
        #expect(labels[2].text == "Marker with  spaces")
        #expect(labels[3].text.isEmpty && labels[3].end == 7)
        #expect(labels[4].lowHz == nil && labels[4].highHz == 800)
    }

    @Test func labelExportRoundTripsByteForByte() {
        let parsed = LabelFile.parse(Self.audacityLabels)
        let exported = LabelFile.export(parsed.map(\.label))
        #expect(exported == Self.audacityLabels.replacingOccurrences(of: "\n\n", with: "\n"))
        #expect(LabelFile.parse(exported) == parsed)
    }

    @Test func parsesLegacyAndOddLabelLines() {
        let text = "2.5\tOne-sided label\r\n3,25\t4,5\tComma decimals\r\nnot a number\tx\n10 Space separated\n"
        let labels = LabelFile.parse(text)
        #expect(labels.count == 3)
        #expect(labels[0] == ParsedLabel(start: 2.5, end: 2.5, text: "One-sided label"))
        #expect(labels[1].start == 3.25 && labels[1].end == 4.5)
        #expect(labels[2] == ParsedLabel(start: 10, end: 10, text: "Space separated"))
    }

    static let eqXML = """
    <?xml version="1.0" standalone="no" ?>
    <equalizationeffect>
    \t<curve name="Telephone">
    \t\t<point f="20.000000000000" d="-30.000000000000"/>
    \t\t<point f="300.000000000000" d="0.000000000000"/>
    \t\t<point f="3400.000000000000" d="0.000000000000"/>
    \t\t<point f="20000.000000000000" d="-30.000000000000"/>
    \t</curve>
    \t<curve name="Bass &amp; Treble">
    \t\t<point f="100.0" d="6.5"/>
    \t\t<point f="10000.0" d="4.25"/>
    \t</curve>
    </equalizationeffect>
    """

    @Test func eqCurvesParseAndRoundTrip() throws {
        let curves = try AudacityEQCurves.parse(Data(Self.eqXML.utf8))
        #expect(curves.map(\.name) == ["Telephone", "Bass & Treble"])
        #expect(curves[0].points == [CurvePoint(x: 20, y: -30), CurvePoint(x: 300, y: 0), CurvePoint(x: 3400, y: 0), CurvePoint(x: 20000, y: -30)])
        let exported = AudacityEQCurves.export(curves)
        let again = try AudacityEQCurves.parse(exported)
        #expect(again.map(\.name) == curves.map(\.name))
        #expect(again.map(\.points) == curves.map(\.points))
        #expect(throws: AudacityEQCurves.ParseError.self) { try AudacityEQCurves.parse(Data("<presets/>".utf8)) }
        #expect(throws: AudacityEQCurves.ParseError.self) { try AudacityEQCurves.parse(Data("<unclosed".utf8)) }
    }

    @Test func sampleDataImportFormats() throws {
        let mono = try SampleDataImport.parse("0.5\n-0.25\n\n# comment\n1e-3\n")
        #expect(mono == [[0.5, -0.25, 0.001]])
        let csv = try SampleDataImport.parse("left,right\n0.1,0.2\n0.3, -0.4\n-1;1\n")
        #expect(csv == [[0.1, 0.3, -1], [0.2, -0.4, 1]])
        let tabs = try SampleDataImport.parse("0\t1\t2\n3\t4\t5")
        #expect(tabs.count == 3 && tabs[2] == [2, 5])
        #expect(throws: SampleDataImport.ParseError.inconsistentColumns(line: 3)) { try SampleDataImport.parse("1,2\n3,4\n5\n") }
        #expect(throws: SampleDataImport.ParseError.notNumeric(line: 2, token: "abc")) { try SampleDataImport.parse("1\nabc\n") }
        #expect(throws: SampleDataImport.ParseError.empty) { try SampleDataImport.parse("# nothing\n") }
    }
}
