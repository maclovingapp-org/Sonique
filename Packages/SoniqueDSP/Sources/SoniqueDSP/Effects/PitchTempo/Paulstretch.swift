import Accelerate
import Foundation

/// Paulstretch (Nasca Octavian Paul's extreme time stretch): windowed frames of the input are
/// re-synthesised with randomised phases and overlap-added at half-window hops while the read
/// position advances `stretch` times slower.
///
/// Window: Paul's `(1 − x²)^1.25`; the window length is the time resolution rounded up to a
/// power of two (≥ 128). One random phase set is shared by all channels so the stereo image
/// survives. Output length is exactly `round(input × stretch)`.
public final class Paulstretch: OfflineProcessor {
    private let stretch: Double
    private let timeResolution: Double
    private var windowSize = 0
    private var hop = 0
    private var channelCount = 1
    private var history = CreativeKit.InputHistory(channelCount: 1)
    private var ola = CreativeKit.OverlapAdder(channelCount: 1, gain: 1)
    private var gate = CreativeKit.OutputGate(channelCount: 1)
    private var fft = RealFFT(size: 128)
    private var window: [Float] = []
    private var frame: [Float] = []
    private var re: [Float] = []
    private var im: [Float] = []
    private var cosTable: [Float] = []
    private var sinTable: [Float] = []
    private var random = FastRandom(seed: 0x5041_554C)
    private var frameIndex = 0
    private var scratch: [[Float]] = []

    public init(stretch: Double, timeResolution: Double) {
        self.stretch = max(stretch, 1)
        self.timeResolution = max(timeResolution, 0.001)
    }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        channelCount = max(format.channelCount, 1)
        var size = RealFFT.nextPowerOfTwo(max(Int(timeResolution * format.sampleRate), 128))
        // Keep at least one full window inside short selections.
        while size > 128 && Int64(size) > max(format.totalFrames, 128) { size /= 2 }
        windowSize = size
        hop = size / 2
        fft = RealFFT(size: size)
        window = (0..<size).map { i in
            let x = 2 * Double(i) / Double(size) - 1
            return Float(pow(max(1 - x * x, 0), 1.25))
        }
        // Random-phase frames are uncorrelated: power adds, so normalise by √2 · mean(w²).
        let meanSquare = window.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(size)
        history = CreativeKit.InputHistory(channelCount: channelCount)
        ola = CreativeKit.OverlapAdder(channelCount: channelCount, firstFrame: 0, gain: Float(1 / (2.0.squareRoot() * meanSquare)))
        gate = CreativeKit.OutputGate(channelCount: channelCount)
        frame = [Float](repeating: 0, count: size)
        re = [Float](repeating: 0, count: size / 2 + 1)
        im = re
        cosTable = re
        sinTable = re
        scratch = Array(repeating: [], count: channelCount)
        frameIndex = 0
        random = FastRandom(seed: 0x5041_554C)
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        history.append(chunk.channels, count: chunk.frameCount)
        render()
        gate.emit(limit: Int((Double(history.total) * stretch).rounded(.down)), into: &output)
    }

    public func finish(into output: inout AudioOutput) throws {
        history.ended = true
        render()
        ola.emit(upTo: ola.writtenEnd, into: &scratch)
        flushScratch()
        gate.finish(length: Int((Double(history.total) * stretch).rounded()), into: &output)
    }

    private func render() {
        while true {
            let center = Int((Double(frameIndex * hop) / stretch).rounded())
            guard history.isAvailable(through: center + hop) else { break }
            if history.ended && center - hop >= history.total { break }
            synthesizeFrame(inputCenter: center, outputCenter: frameIndex * hop)
            ola.emit(upTo: frameIndex * hop, into: &scratch)
            flushScratch()
            frameIndex += 1
            let next = Int((Double(frameIndex * hop) / stretch).rounded())
            history.discard(before: next - hop - 2)
        }
    }

    private func flushScratch() {
        for c in 0..<channelCount {
            gate.push(channel: c, scratch[c])
            scratch[c].removeAll(keepingCapacity: true)
        }
    }

    private func synthesizeFrame(inputCenter: Int, outputCenter: Int) {
        let bins = windowSize / 2 + 1
        for k in 0..<bins {
            let phi = Float(random.unit() * 2 * Double.pi)
            cosTable[k] = cos(phi)
            sinTable[k] = sin(phi)
        }
        for c in 0..<channelCount {
            frame.withMutableBase { f in
                history.read(channel: c, from: inputCenter - hop, count: windowSize, into: f)
                window.withBase { vDSP_vmul(f, 1, $0, 1, f, 1, vDSP_Length(windowSize)) }
                re.withMutableBase { r in
                    im.withMutableBase { i in
                        fft.forward(f, real: r, imag: i)
                        // Keep magnitudes, replace phases.
                        for k in 0..<bins {
                            let m = (r[k] * r[k] + i[k] * i[k]).squareRoot()
                            r[k] = m * cosTable[k]
                            i[k] = m * sinTable[k]
                        }
                        i[0] = 0
                        i[bins - 1] = 0
                        fft.inverse(real: r, imag: i, output: f)
                    }
                }
                window.withBase { vDSP_vmul(f, 1, $0, 1, f, 1, vDSP_Length(windowSize)) }
                ola.add(channel: c, at: outputCenter - hop, f, count: windowSize)
            }
        }
    }
}
