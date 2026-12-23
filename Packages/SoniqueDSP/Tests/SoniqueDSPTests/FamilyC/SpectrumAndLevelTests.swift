import Foundation
import Testing
@testable import SoniqueDSP

@Suite struct SpectrumAndLevelTests {
    let sr = 48_000.0

    @Test func analyzersAreRegisteredAndSilent() throws {
        let ids = ["contrast", "plotSpectrum", "findClipping", "measureRMS", "beatFinder", "labelSounds", "regularIntervalLabels",
                   "sampleDataExport", "silenceFinder", "soundFinder", "tuner", "loudnessReport", "stereoAnalysis", "dspBenchmark"]
        let input = [Signal.sine(440, count: 9000, amplitude: 0.5), Signal.sine(440, count: 9000, amplitude: 0.5)]
        for id in ids {
            let d = try FamilyC.descriptor("sonique.\(id)")
            #expect(d.kind == .analyzer && d.category == .analyzer)
            let p = d.makeOffline(id == "dspBenchmark" ? FamilyC.parameters(d, ["testDuration": .number(20)]) : d.defaultParameters)
            #expect(p.needsAnalysisPass)
            let out = try Signal.run(p, input)
            #expect(out.allSatisfy { $0.isEmpty }, "\(id) produced audio")
            #expect(p.report() != nil)
        }
    }

    @Test func contrastPassFailBoundary() {
        let fg = [Signal.sine(1000, count: 48_000, amplitude: 1)]
        let pass = MeasureKit.Contrast.measure(foreground: fg, background: [Signal.sine(1000, count: 48_000, amplitude: 0.0999)], sampleRate: sr)
        #expect(abs(pass.foregroundRMSdB + 3.0103) < 0.01)
        #expect(pass.differenceDB > 20 && pass.differenceDB < 20.02)
        #expect(pass.passesWCAG)
        let fail = MeasureKit.Contrast.measure(foreground: fg, background: [Signal.sine(1000, count: 48_000, amplitude: 0.1001)], sampleRate: sr)
        #expect(fail.differenceDB < 20 && fail.differenceDB > 19.98)
        #expect(!fail.passesWCAG)
        let silentBackground = MeasureKit.Contrast.measure(foreground: fg, background: [[Float](repeating: 0, count: 100)], sampleRate: sr)
        #expect(silentBackground.passesWCAG)
    }

    @Test func contrastDescriptorReportsSelectionRMS() throws {
        let r = try FamilyC.analyze("sonique.contrast", ["role": .number(1)], [Signal.sine(1000, count: 48_000, amplitude: 0.1)]).report
        #expect(r?.title == "Contrast: Background")
        #expect(FamilyC.line(r, "Background RMS") == "-23.01 dB")
    }

    @Test func measureRMSOfSine() throws {
        let mono = try FamilyC.analyze("sonique.measureRMS", [:], [Signal.sine(1000, count: 48_000)]).report
        #expect(FamilyC.line(mono, "Mono") == "-3.01 dB")
        let stereo = try FamilyC.analyze("sonique.measureRMS", [:], [Signal.sine(1000, count: 48_000), Signal.sine(1000, count: 48_000, amplitude: 0.5)]).report
        #expect(FamilyC.line(stereo, "Left") == "-3.01 dB")
        #expect(FamilyC.line(stereo, "Right") == "-9.03 dB")
        #expect(FamilyC.line(stereo, "Stereo") == "-5.05 dB")
    }

    @Test(arguments: [WindowFunction.rectangular, .bartlett, .hamming, .hann, .blackman, .blackmanHarris, .welch, .gaussian25, .gaussian45])
    func spectrumPeakAtToneFrequency(window: WindowFunction) {
        let x = Signal.sine(1000, count: 96_000, amplitude: 0.5)
        for size in [512, 1024, 4096, 16_384] {
            let r = MeasureKit.SpectrumAnalyzer.compute(samples: x, sampleRate: sr, size: size, window: window, algorithm: .spectrum, logFrequency: true)
            #expect(r.size == size)
            #expect(abs(r.peakFrequency - 1000) < sr / Double(size) / 2, "\(window) \(size): \(r.peakFrequency)")
            #expect(r.windowCount == 2 * 96_000 / size - 1)
            #expect(r.peakNote.hasPrefix("B5"))
        }
    }

    @Test func spectrumLevelIsCalibratedToZeroDBForFullScaleSine() {
        // 1500 Hz is exactly bin 32 of a 1024-point FFT at 48 kHz.
        let x = Signal.sine(1500, count: 48_000)
        let rect = MeasureKit.SpectrumAnalyzer.compute(samples: x, sampleRate: sr, size: 1024, window: .rectangular, algorithm: .spectrum, logFrequency: false)
        #expect(abs(rect.values[32]) < 0.05)
        #expect(abs(rect.peakValue) < 0.05)
        let hann = MeasureKit.SpectrumAnalyzer.compute(samples: x, sampleRate: sr, size: 1024, window: .hann, algorithm: .spectrum, logFrequency: false)
        #expect(abs(hann.values[32]) < 0.05)
        #expect(hann.points.count == 512 && hann.points[32].x == 1500)
        let logged = MeasureKit.SpectrumAnalyzer.compute(samples: x, sampleRate: sr, size: 1024, window: .hann, algorithm: .spectrum, logFrequency: true)
        #expect(logged.points.count == 511 && logged.curve.logX)
    }

    @Test(arguments: [MeasureKit.SpectrumAlgorithm.autocorrelation, .cubeRootAutocorrelation, .enhancedAutocorrelation, .cepstrum])
    func lagAlgorithmsFindThePeriod(algorithm: MeasureKit.SpectrumAlgorithm) {
        // 200 Hz with harmonics (period 240 samples at 48 kHz).
        let n = 96_000
        let x: [Float] = (0..<n).map { i in
            let t = Double(i) / sr
            return Float((1...8).reduce(0.0) { $0 + sin(2 * .pi * 200 * Double($1) * t) / Double($1) } * 0.3)
        }
        let r = MeasureKit.SpectrumAnalyzer.compute(samples: x, sampleRate: sr, size: 4096, window: .hann, algorithm: algorithm, logFrequency: true)
        #expect(abs(r.peakX - 0.005) < 2 / sr, "\(algorithm): peak lag \(r.peakX)")
        #expect(abs(r.peakFrequency - 200) < 2, "\(algorithm): \(r.peakFrequency) Hz")
        #expect(!r.curve.logX)
    }

    @Test func spectrumExportAndMultichannelAveraging() {
        let x = Signal.sine(1000, count: 8192, amplitude: 0.5)
        let mono = MeasureKit.SpectrumAnalyzer.compute(samples: x, sampleRate: sr, size: 1024, window: .hann, algorithm: .spectrum, logFrequency: true)
        let stereo = MeasureKit.SpectrumAnalyzer.compute(channels: [x, x], sampleRate: sr, size: 1024, window: .hann, algorithm: .spectrum, logFrequency: true)
        #expect(mono.values == stereo.values)
        let lines = mono.exportText.split(separator: "\n")
        #expect(lines.first == "Frequency (Hz)\tLevel (dB)")
        #expect(lines.count == 512)
        #expect(lines[1].hasPrefix("46.875000\t"))
        let ac = MeasureKit.SpectrumAnalyzer.compute(samples: x, sampleRate: sr, size: 1024, window: .hann, algorithm: .autocorrelation, logFrequency: true)
        let acLines = ac.exportText.split(separator: "\n")
        #expect(acLines.first == "Lag (seconds)\tFrequency (Hz)\tLevel")
        #expect(acLines[1].hasPrefix("0.000021\t48000.000000\t"))
        // Shorter than one window: zero-padded single window.
        let short = MeasureKit.SpectrumAnalyzer.compute(samples: Array(x.prefix(300)), sampleRate: sr, size: 1024, window: .hann, algorithm: .spectrum, logFrequency: true)
        #expect(short.windowCount == 1)
    }

    @Test func plotSpectrumDescriptorReport() throws {
        let r = try FamilyC.analyze("sonique.plotSpectrum", ["size": .number(4)], [Signal.sine(440, count: 48_000, amplitude: 0.5)]).report
        let report = try #require(r)
        #expect(report.plot?.points.count == 1023)
        #expect(report.exportText?.hasPrefix("Frequency (Hz)\tLevel (dB)\n") == true)
        #expect(FamilyC.line(report, "Peak")?.contains("A4") == true)
    }

    @Test func findClippingFindsInjectedRuns() throws {
        var x = Signal.sine(300, count: 48_000, amplitude: 0.5)
        for i in 10_000..<10_005 { x[i] = 1 }
        for i in 30_000..<30_010 { x[i] = -1 }
        for i in 40_000..<40_002 { x[i] = 1 }       // too short for the start threshold of 3
        let r = try FamilyC.analyze("sonique.findClipping", [:], [x, Signal.sine(300, count: 48_000, amplitude: 0.5)]).report
        let labels = try #require(r?.labels)
        #expect(labels.count == 2)
        #expect(labels.allSatisfy { $0.text == "Clipped" })
        #expect(abs(labels[0].start - 10_000 / sr) < 1e-9 && abs(labels[0].end - 10_005 / sr) < 1e-9)
        #expect(abs(labels[1].start - 30_000 / sr) < 1e-9 && abs(labels[1].end - 30_010 / sr) < 1e-9)
        let strict = try FamilyC.analyze("sonique.findClipping", ["start": .number(6)], [x]).report
        #expect(strict?.labels.count == 1)
    }

    @Test func stereoCorrelation() {
        let noise = { (seed: UInt64) -> [Float] in
            var r = FastRandom(seed: seed)
            return (0..<48_000).map { _ in r.bipolar() * 0.5 }
        }
        let a = noise(1), b = noise(2)
        let same = MeasureKit.StereoAnalysis.measure(left: a, right: a)
        #expect(abs(same.correlation - 1) < 1e-6 && same.isMonoCompatible && abs(same.monoLossDB) < 1e-6 && same.width < 1e-3)
        let inverted = MeasureKit.StereoAnalysis.measure(left: a, right: a.map { -$0 })
        #expect(abs(inverted.correlation + 1) < 1e-6 && !inverted.isMonoCompatible)
        let uncorrelated = MeasureKit.StereoAnalysis.measure(left: a, right: b)
        #expect(abs(uncorrelated.correlation) < 0.03)
        #expect(abs(uncorrelated.monoLossDB + 3.01) < 0.2 && abs(uncorrelated.width - 1) < 0.05)
        let leftHeavy = MeasureKit.StereoAnalysis.measure(left: a, right: a.map { $0 * 0.5 })
        #expect(leftHeavy.balance < 0 && abs(leftHeavy.balanceDB + 6.0206) < 0.01)
        let points = MeasureKit.StereoAnalysis.vectorscope(left: a, right: a, maxPoints: 1000)
        #expect(points.count == 1000 && points.allSatisfy { $0.side == 0 })
    }

    @Test func stereoAnalysisDescriptor() throws {
        let a = Signal.sine(500, count: 24_000, amplitude: 0.5)
        let r = try FamilyC.analyze("sonique.stereoAnalysis", [:], [a, a.map { -$0 }]).report
        #expect(FamilyC.line(r, "Phase correlation") == "-1.000")
        #expect(r?.passed == false)
        #expect((r?.plot?.points.count ?? 0) > 1000)
    }

    @Test func loudnessReportHitsMinus23LUFS() throws {
        let amp = Float(Decibels.toLinear(-23.0))
        let x = Signal.sine(1000, count: 480_000, amplitude: amp)
        let d = try FamilyC.descriptor("sonique.loudnessReport")
        let p = d.makeOffline(d.defaultParameters)
        _ = try Signal.run(p, [x, x])
        let analyzer = try #require(p as? MeasureKit.LoudnessReportAnalyzer)
        #expect(abs(analyzer.integratedLoudness + 23) < 0.1)
        let r = p.report()
        #expect(FamilyC.line(r, "Integrated loudness") == "-23.0 LUFS")
        #expect(FamilyC.line(r, "Max momentary") == "-23.0 LUFS")
        #expect(FamilyC.line(r, "Max short-term") == "-23.0 LUFS")
        #expect(FamilyC.line(r, "Sample peak") == "-23.0 dBFS")
    }

    @Test func tunerNamesTheNote() throws {
        for (hz, note) in [(440.0, "A4"), (261.6256, "C4"), (98.0, "G2")] {
            let r = try FamilyC.analyze("sonique.tuner", [:], [Signal.sine(hz, count: 48_000, amplitude: 0.5)]).report
            #expect(FamilyC.line(r, "Note") == note)
            let cents = try #require(FamilyC.line(r, "Cents"))
            #expect(abs(Double(cents.replacingOccurrences(of: " ct", with: "")) ?? 99) < 2, "\(hz): \(cents)")
        }
        let reading = try #require(MeasureKit.Tuner.estimate(samples: Signal.sine(452, count: 20_000), sampleRate: sr))
        #expect(reading.note == "A4" && reading.cents > 40 && reading.cents < 50)
    }

    @Test func dspBenchmarkReportsThroughput() {
        let results = MeasureKit.DSPBenchmark.run(seconds: 0.01, sampleRate: sr)
        #expect(results.count == 3)
        #expect(results.allSatisfy { $0.samplesPerSecond > sr && $0.iterations > 0 })
    }
}
