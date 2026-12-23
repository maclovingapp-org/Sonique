import Foundation
import Testing
@testable import SoniqueDSP

@Suite struct LabelAnalyzerTests {
    let sr = 48_000.0

    /// Silence with 1 kHz bursts at the given (start, end) seconds.
    private func bursts(_ spans: [(Double, Double)], length: Double, amplitude: Float = 0.5) -> [Float] {
        var x = [Float](repeating: 0, count: Int(length * sr))
        for (s, e) in spans {
            for i in Int(s * sr)..<Int(e * sr) { x[i] = amplitude * Float(sin(2 * Double.pi * 1000 * Double(i) / sr)) }
        }
        return x
    }

    @Test func numberedLabelTemplates() {
        #expect(MeasureKit.numberedLabel("Sound ##1", index: 0) == "Sound 1")
        #expect(MeasureKit.numberedLabel("Take ##01", index: 8) == "Take 09")
        #expect(MeasureKit.numberedLabel("##5 go", index: 1) == "6 go")
        #expect(MeasureKit.numberedLabel("Part ##", index: 2) == "Part 3")
        #expect(MeasureKit.numberedLabel("Plain", index: 4) == "Plain")
    }

    @Test func beatFinderFindsClicks() throws {
        let times = (0..<8).map { 0.25 + Double($0) * 0.5 }
        var x = [Float](repeating: 0, count: Int(4.5 * sr))
        for t in times {
            let start = Int(t * sr)
            for i in 0..<Int(0.05 * sr) {
                let tt = Double(i) / sr
                x[start + i] = Float(0.9 * sin(2 * Double.pi * 60 * tt) * exp(-tt / 0.015))
            }
        }
        let r = try FamilyC.analyze("sonique.beatFinder", [:], [x, x]).report
        let labels = try #require(r?.labels)
        #expect(labels.count == times.count)
        for (label, t) in zip(labels, times) {
            #expect(label.text == "B" && label.start == label.end)
            #expect(label.start >= t && label.start - t < 0.06, "beat at \(t) labelled \(label.start)")
        }
    }

    @Test func labelSoundsRegionsPointsAndBetween() throws {
        let x = bursts([(1, 1.5), (3, 3.5), (5, 5.5)], length: 7)
        let regions = try #require(try FamilyC.analyze("sonique.labelSounds", [:], [x]).report?.labels)
        #expect(regions.map(\.text) == ["Sound 1", "Sound 2", "Sound 3"])
        for (label, s) in zip(regions, [1.0, 3.0, 5.0]) {
            #expect(abs(label.start - s) < 0.011 && abs(label.end - (s + 0.5)) < 0.011)
        }
        let before = try #require(try FamilyC.analyze("sonique.labelSounds", ["labelType": .number(0), "maximumLeading": .number(0.2), "text": .text("S##01")], [x]).report?.labels)
        #expect(before.map(\.text) == ["S01", "S02", "S03"])
        for (label, s) in zip(before, [0.8, 2.8, 4.8]) { #expect(abs(label.start - s) < 0.011 && label.start == label.end) }
        let after = try #require(try FamilyC.analyze("sonique.labelSounds", ["labelType": .number(1), "maximumTrailing": .number(5)], [x]).report?.labels)
        // Trailing silence stops at the next sound (and at the end of the audio).
        #expect(after.map(\.start).map { ($0 * 100).rounded() / 100 } == [3.0, 5.0, 7.0])
        let between = try #require(try FamilyC.analyze("sonique.labelSounds", ["labelType": .number(3)], [x]).report?.labels)
        #expect(between.count == 2)
        #expect(abs(between[0].start - 1.5) < 0.011 && abs(between[0].end - 3.0) < 0.011)
        // A higher minimum silence merges everything into one sound.
        let merged = try #require(try FamilyC.analyze("sonique.labelSounds", ["minimumSilence": .number(2)], [x]).report?.labels)
        #expect(merged.count == 1)
        // Minimum label interval merges sounds that start too soon after the previous one.
        let spaced = try #require(try FamilyC.analyze("sonique.labelSounds", ["minimumInterval": .number(2.5)], [x]).report?.labels)
        #expect(spaced.count == 2)
    }

    @Test func labelSoundsMeasurements() throws {
        // A 0.5-amplitude sine: peak −6 dB, RMS −9 dB, average −9.9 dB. Threshold −8 dB only passes peak.
        let x = bursts([(1, 2)], length: 3)
        let peak = try FamilyC.analyze("sonique.labelSounds", ["threshold": .number(-8), "measurement": .number(0)], [x]).report?.labels.count
        let avg = try FamilyC.analyze("sonique.labelSounds", ["threshold": .number(-8), "measurement": .number(1)], [x]).report?.labels.count
        let rms = try FamilyC.analyze("sonique.labelSounds", ["threshold": .number(-8), "measurement": .number(2)], [x]).report?.labels.count
        #expect(peak == 1 && avg == 0 && rms == 0)
        let rmsLow = try FamilyC.analyze("sonique.labelSounds", ["threshold": .number(-9.5), "measurement": .number(2)], [x]).report?.labels.count
        #expect(rmsLow == 1)
    }

    @Test func silenceAndSoundFinder() throws {
        let x = bursts([(0, 1), (3, 4)], length: 4)
        let silence = try #require(try FamilyC.analyze("sonique.silenceFinder", [:], [x, x]).report?.labels)
        #expect(silence.count == 1)
        #expect(abs(silence[0].start - 2.7) < 0.011 && silence[0].text == "S")
        let sounds = try #require(try FamilyC.analyze("sonique.soundFinder", ["finalLabel": .number(1)], [x, x]).report?.labels)
        #expect(sounds.map(\.text) == ["1", "2", "End"])
        #expect(sounds[0].start == 0 && abs(sounds[0].end - 1.1) < 0.011)
        #expect(abs(sounds[1].start - 2.9) < 0.011 && abs(sounds[1].end - 4.0) < 1e-9)
        #expect(abs(sounds[2].start - 4.0) < 1e-9)
        // Short gaps do not split sounds.
        let short = try #require(try FamilyC.analyze("sonique.soundFinder", ["minimumDuration": .number(2.5)], [x]).report?.labels)
        #expect(short.count == 1)
    }

    @Test func regularIntervalLabelsCountAndSpacing() throws {
        typealias S = MeasureKit.RegularIntervalSettings
        let both = S(mode: 0, number: 10, interval: 10, region: 0, adjust: false, text: "Label", digits: 2, firstNumber: 1).labels(length: 60)
        #expect(both.count == 10 && both[9].start == 90)
        #expect(both[0].text == "01Label" && both[9].text == "10Label")
        let byNumber = S(mode: 1, number: 5, interval: 1, region: 0, adjust: true, text: "L", digits: 5, firstNumber: 0).labels(length: 60)
        #expect(byNumber.map(\.start) == [0, 15, 30, 45, 60])
        #expect(byNumber[1].text == "L01")
        let evenly = S(mode: 1, number: 4, interval: 1, region: 0, adjust: false, text: "L", digits: 0, firstNumber: 1).labels(length: 60)
        #expect(evenly.map(\.start) == [0, 15, 30, 45] && evenly[0].text == "L")
        let byInterval = S(mode: 2, number: 1, interval: 7, region: 2, adjust: false, text: "X", digits: 1, firstNumber: 1).labels(length: 60)
        #expect(byInterval.count == 9 && byInterval[8].start == 56 && byInterval[0].end == 2)
        let adjusted = S(mode: 2, number: 1, interval: 7, region: 0, adjust: true, text: "X", digits: 3, firstNumber: 1).labels(length: 60)
        #expect(adjusted.count == 10 && abs(adjusted[9].start - 60) < 1e-9 && adjusted[0].text == "001X")
        // Through the descriptor (uses only the region length).
        let r = try FamilyC.analyze("sonique.regularIntervalLabels", ["mode": .number(2), "interval": .number(10)],
                                    [[Float](repeating: 0, count: 60_000)], sampleRate: 1000).report
        #expect(r?.labels.count == 7)
        #expect(r?.labels.last?.start == 60)
    }

    @Test func sampleDataExportFormats() throws {
        let l: [Float] = [0.5, 0.25, -1, 0], r: [Float] = [-0.5, 0, 1, 0.125]
        typealias E = MeasureKit.SampleDataExport
        let txt = E.render([Array(l.prefix(3)), Array(r.prefix(3))], sampleRate: 48_000, options: .init(header: .standard, headerText: "My clip"))
        let lines = txt.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines[0] == "My clip")
        #expect(lines[1] == "Sample Rate: 48000 Hz. Sample values on linear scale.")
        #expect(lines[2] == "Length processed: 3 samples, 0.00006 seconds.")
        #expect(lines[3] == "2 channels (stereo).")
        #expect(lines[4] == "Peak amplitude: 1.000000 (linear), 0.0000 dB.")
        #expect(lines[5] == "" && lines[6] == "L\tR")
        #expect(lines[7] == "0.500000\t-0.500000" && lines[9] == "-1.000000\t1.000000")

        let csv = E.render([l, r], sampleRate: 48_000, options: .init(dataFormat: .indexed, header: .none, output: .csv))
        #expect(csv == "1,0.500000,-0.500000\n2,0.250000,0.000000\n3,-1.000000,1.000000\n4,0.000000,0.125000\n")

        let db = E.render([l], sampleRate: 48_000, options: .init(decibels: true, dataFormat: .timeIndexed, header: .none))
        let dbLines = db.split(separator: "\n")
        #expect(dbLines.prefix(3) == ["0.000000\t-6.0206", "0.000021\t-12.0412", "0.000042\t0.0000"])
        #expect(dbLines[3].hasSuffix("\t-inf"))

        let alternate = E.render([l, r], sampleRate: 48_000, options: .init(header: .none, layout: .alternate))
        #expect(alternate.split(separator: "\n").prefix(3) == ["L\t0.500000", "R\t-0.500000", "L\t0.250000"])
        let leftFirst = E.render([l, r], sampleRate: 48_000, options: .init(header: .none, layout: .leftFirst))
        #expect(leftFirst.split(separator: "\n")[4] == "R\t-0.500000")

        let html = E.render([l, r], sampleRate: 48_000, options: .init(header: .all, headerText: "<b>", output: .html))
        #expect(html.hasPrefix("<!DOCTYPE html>"))
        #expect(html.contains("<p>&lt;b&gt;</p>"))
        #expect(html.contains("<th>L</th><th>R</th>"))
        #expect(html.contains("<tr><td>0.500000</td><td>-0.500000</td></tr>"))
        #expect(html.contains("DC offset (channel 1): -0.062500 (linear)."))

        let report = try FamilyC.analyze("sonique.sampleDataExport", ["limit": .number(2), "outputFormat": .number(1), "header": .number(0)], [l, r], chunk: 1).report
        #expect(report?.exportText == "0.500000,-0.500000\n0.250000,0.000000\n")
        #expect(FamilyC.line(report, "Format") == "csv")
    }
}
