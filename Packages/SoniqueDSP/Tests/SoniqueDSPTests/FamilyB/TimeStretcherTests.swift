import Foundation
import Testing
@testable import SoniqueDSP

@Suite struct TimeStretcherTests {
    @Test(arguments: TimeStretcher.Mode.allCases)
    func outputLengthIsExact(mode: TimeStretcher.Mode) {
        let x = FB.sine(330, seconds: 1.3)
        for ratio in [0.5, 0.8, 1.25, 2.0] {
            let y = TimeStretcher.render([x, x], sampleRate: FB.sr, timeRatio: ratio, pitchRatio: 1, mode: mode)
            let expected = Int((Double(x.count) * ratio).rounded())
            #expect(y.count == 2)
            #expect(y[0].count == expected && y[1].count == expected, "\(mode) \(ratio): \(y[0].count) vs \(expected)")
        }
    }

    @Test func streamingLengthIsExactForOddChunks() {
        let x = FB.sine(200, seconds: 0.77)
        let s = TimeStretcher(channelCount: 1, sampleRate: FB.sr, mode: .music)
        s.timeRatio = 1.37
        s.pitchRatio = 0.9
        var out = AudioOutput(channelCount: 1)
        var pos = 0
        x.withUnsafeBufferPointer { buf in
            while pos < x.count {
                let n = min(1_013, x.count - pos)
                s.process(AudioChunk(channels: [UnsafeBufferPointer(rebasing: buf[pos..<(pos + n)])], frameCount: n, startFrame: Int64(pos)), into: &out)
                pos += n
            }
        }
        s.finish(into: &out)
        #expect(out.frameCount == Int((Double(x.count) * 1.37).rounded()))
    }

    @Test(arguments: TimeStretcher.Mode.allCases)
    func pitchShiftFifthUp(mode: TimeStretcher.Mode) {
        let x = FB.sine(220, seconds: 1.5)
        let y = TimeStretcher.render([x], sampleRate: FB.sr, timeRatio: 1, pitchRatio: pow(2, 7.0 / 12), mode: mode)
        #expect(y[0].count == x.count)
        let f = FB.pitch(y[0][24_000..<(24_000 + 8192)])
        #expect(abs(f / 329.63 - 1) < 0.01, "\(mode): \(f) Hz")
        // Level is preserved (no big gain error).
        let level = FB.rms(y[0][12_000..<60_000]) / FB.rms(x[12_000..<60_000])
        #expect(level > 0.7 && level < 1.3, "\(mode): level \(level)")
        // Spectral purity: nearly all energy sits in the shifted partial.
        let slice = y[0][24_000..<48_000]
        let purity = FB.toneLevel(slice, hz: 220 * pow(2, 7.0 / 12)) / (FB.rms(slice) * 2.0.squareRoot())
        #expect(purity > 0.95, "\(mode): purity \(purity)")
    }

    @Test func transientsStaySharp() {
        // A click train stretched ×2 keeps its clicks short (energy concentrated near each click).
        var x = [Float](repeating: 0, count: 96_000)
        for k in stride(from: 12_000, to: 90_000, by: 12_000) { for i in 0..<48 { x[k + i] = Float(0.8 * exp(-Double(i) / 8)) } }
        let y = TimeStretcher.render([x], sampleRate: FB.sr, timeRatio: 2, pitchRatio: 1, mode: .music)
        let click = 4 * 12_000 * 2
        let near = FB.rms(y[0][(click - 480)..<(click + 1_440)])
        let far = FB.rms(y[0][(click + 6_000)..<(click + 12_000)])
        #expect(FB.db(near) - FB.db(far) > 20, "near \(FB.db(near)) far \(FB.db(far))")
    }

    @Test(arguments: TimeStretcher.Mode.allCases)
    func stretchPreservesPitch(mode: TimeStretcher.Mode) {
        let x = FB.sine(220, seconds: 1.0)
        for ratio in [0.8, 1.25, 2.0] {
            let y = TimeStretcher.render([x], sampleRate: FB.sr, timeRatio: ratio, pitchRatio: 1, mode: mode)
            let mid = y[0].count / 2
            let f = FB.pitch(y[0][(mid - 4096)..<(mid + 4096)])
            #expect(abs(f / 220 - 1) < 0.01, "\(mode) \(ratio): \(f) Hz")
        }
    }

    @Test(arguments: TimeStretcher.Mode.allCases)
    func identicalChannelsStayIdentical(mode: TimeStretcher.Mode) {
        var x = FB.sine(180, seconds: 1)
        let n = FB.noise(count: x.count, amplitude: 0.1)
        for i in x.indices { x[i] += n[i] }
        let y = TimeStretcher.render([x, x], sampleRate: FB.sr, timeRatio: 1.3, pitchRatio: 1.1, mode: mode)
        #expect(FB.correlation(y[0], y[1]) > 0.9999)
    }

    @Test func alignmentOfOutputStart() {
        // An impulse near the start stays near the start (latency compensated).
        var x = [Float](repeating: 0, count: 48_000)
        x[4_800] = 1
        for mode in TimeStretcher.Mode.allCases {
            let y = TimeStretcher.render([x], sampleRate: FB.sr, timeRatio: 2, pitchRatio: 1, mode: mode)
            let peak = y[0].indices.max { abs(y[0][$0]) < abs(y[0][$1]) } ?? 0
            #expect(abs(peak - 9_600) < 2_400, "\(mode): impulse at \(peak)")
        }
    }

    @Test(.enabled(if: FB.isRelease), arguments: TimeStretcher.Mode.allCases)
    func fasterThanTenTimesRealtime(mode: TimeStretcher.Mode) {
        let seconds = 20.0
        var l = FB.sine(220, seconds: seconds)
        let n = FB.noise(count: l.count, amplitude: 0.05)
        for i in l.indices { l[i] += n[i] }
        let r = l.reversed() as [Float]
        let clock = ContinuousClock()
        for ratio in [0.8, 1.25] {
            let elapsed = clock.measure {
                _ = TimeStretcher.render([l, r], sampleRate: FB.sr, timeRatio: ratio, pitchRatio: 1, mode: mode)
            }
            let secs = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
            #expect(seconds / secs >= 10, "\(mode) ×\(ratio): \(seconds / secs)× real time")
        }
    }
}
