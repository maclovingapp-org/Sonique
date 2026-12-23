import Accelerate
import Foundation
import SoniqueCore
import SoniqueDSP

/// Computes spectrogram columns and tiles with `RealFFT` (vDSP).
///
/// * **Frequencies** — windowed, zero-padded FFT; power normalized so a full-scale sine reads
///   0 dB (`4|X|² / (Σw)²`).
/// * **Reassignment** — Auger–Flandrin time/frequency reassignment with time-ramped and
///   derivative windows: `k̂ = k − Im(X_dh·X_h*)/|X_h|² · N/2π`, `t̂ = Re(X_th·X_h*)/|X_h|²`;
///   energy is accumulated at the reassigned cell (neighbouring columns included).
/// * **Pitch (EAC)** — Tolonen–Karjalainen enhanced autocorrelation: ACF of `|X|^(2/3)` (linear,
///   via a 2N FFT), clipped, minus its 2× time-stretched copy; displayed on the frequency axis
///   by reading lag `N/k` for bin `k`, so every frequency scale (notably Period) applies.
///
/// Not thread-safe: use one analyzer per task.
final class SpectrogramAnalyzer {
    let analysis: SpectrogramAnalysis
    private let fft: RealFFT
    private let eacFFT: RealFFT?
    private let window: [Float]
    private let timeWindow: [Float]
    private let derivWindow: [Float]
    private let norm: Float
    private let frame: UnsafeMutablePointer<Float>
    private let raw: UnsafeMutablePointer<Float>
    private let bufs: UnsafeMutablePointer<Float>
    private let binCount: Int
    /// dB floor for empty cells.
    static let floorDB: Float = -200

    init(analysis: SpectrogramAnalysis) {
        self.analysis = analysis
        let n = analysis.fftSize, w = analysis.windowSize
        fft = RealFFT(size: n)
        eacFFT = analysis.algorithm == .pitchEAC ? RealFFT(size: 2 * n) : nil
        let win = analysis.window.make(size: w)
        window = win
        timeWindow = (0..<w).map { Float($0 - w / 2) * win[$0] }
        derivWindow = (0..<w).map { i in
            let a = i + 1 < w ? win[i + 1] : 0
            let b = i > 0 ? win[i - 1] : 0
            return (a - b) / 2
        }
        let sum = max(vDSP.sum(win), 1e-9)
        norm = 4 / (sum * sum)
        binCount = n / 2 + 1
        frame = .allocate(capacity: 2 * n)
        frame.initialize(repeating: 0, count: 2 * n)
        raw = .allocate(capacity: w)
        raw.initialize(repeating: 0, count: w)
        bufs = .allocate(capacity: 8 * (n + 1))
        bufs.initialize(repeating: 0, count: 8 * (n + 1))
    }

    deinit {
        frame.deallocate()
        raw.deallocate()
        bufs.deallocate()
    }

    // Scratch layout inside `bufs`: 8 vectors of n+1 floats.
    private func buf(_ i: Int) -> UnsafeMutablePointer<Float> { bufs + i * (analysis.fftSize + 1) }

    /// FFT of `samples` (windowSize values) multiplied by `win`, zero-padded to fftSize.
    private func transform(_ samples: UnsafePointer<Float>, _ win: [Float], re: UnsafeMutablePointer<Float>, im: UnsafeMutablePointer<Float>) {
        let w = analysis.windowSize, n = analysis.fftSize
        frame.update(repeating: 0, count: n)
        win.withBase { vDSP_vmul(samples, 1, $0, 1, frame, 1, vDSP_Length(w)) }
        fft.forward(frame, real: re, imag: im)
    }

    /// Normalized power per bin (0 ..< fftSize/2 + 1) of one frame.
    func power(of samples: UnsafePointer<Float>, into power: UnsafeMutablePointer<Float>) {
        let re = buf(0), im = buf(1)
        transform(samples, window, re: re, im: im)
        var split = DSPSplitComplex(realp: re, imagp: im)
        vDSP_zvmags(&split, 1, power, 1, vDSP_Length(binCount))
        var s = norm
        vDSP_vsmul(power, 1, &s, power, 1, vDSP_Length(binCount))
    }

    /// Enhanced-autocorrelation pseudo-power per bin (0 … 1) of one frame.
    func eac(of samples: UnsafePointer<Float>, into out: UnsafeMutablePointer<Float>) {
        guard let big = eacFFT else { return }
        let w = analysis.windowSize, n = analysis.fftSize, m = 2 * n
        let re = buf(0), im = buf(1), r = buf(2), acf = buf(4)
        frame.update(repeating: 0, count: m)
        window.withBase { vDSP_vmul(samples, 1, $0, 1, frame, 1, vDSP_Length(w)) }
        // Bins of the 2N transform need N+1 floats each: use buf(0..1) and buf(2..3) as pairs.
        big.forward(frame, real: re, imag: im)
        var split = DSPSplitComplex(realp: re, imagp: im)
        vDSP_zvmags(&split, 1, r, 1, vDSP_Length(n + 1))
        var count = Int32(n + 1)
        vvcbrtf(re, r, &count)
        im.update(repeating: 0, count: n + 1)
        big.inverse(real: re, imag: im, output: frame)
        let r0 = frame[0]
        out.update(repeating: 0, count: binCount)
        guard r0 > 1e-20 else { return }
        var inv = 1 / r0, zero: Float = 0
        vDSP_vsmul(frame, 1, &inv, acf, 1, vDSP_Length(n + 1))
        vDSP_vthr(acf, 1, &zero, acf, 1, vDSP_Length(n + 1))
        // Subtract the 2× time-stretched ACF and clip (peak pruning).
        let enhanced = buf(6)
        for i in 0...n {
            let half = i % 2 == 0 ? acf[i / 2] : (acf[i / 2] + acf[i / 2 + 1]) / 2
            enhanced[i] = max(0, acf[i] - half)
        }
        for k in 1..<binCount {
            let lag = Double(n) / Double(k)
            let i = Int(lag)
            let f = Float(lag - Double(i))
            let a = enhanced[min(i, n)], b = enhanced[min(i + 1, n)]
            out[k] = a + (b - a) * f
        }
    }

    /// Max-pools `binCount` powers into rows and converts to dB (10·log10), floored.
    private func poolToDB(_ power: UnsafeMutablePointer<Float>, _ out: UnsafeMutablePointer<Float>) {
        let rows = analysis.rows, bpr = analysis.binsPerRow
        if bpr == 1 {
            out.update(from: power, count: rows)
        } else {
            for r in 0..<rows { vDSP_maxv(power + r * bpr, 1, out + r, vDSP_Length(bpr)) }
        }
        Self.toDB(out, rows)
    }

    static func toDB(_ p: UnsafeMutablePointer<Float>, _ n: Int) {
        var tiny: Float = 1e-20, one: Float = 1
        vDSP_vthr(p, 1, &tiny, p, 1, vDSP_Length(n))
        vDSP_vdbcon(p, 1, &one, p, 1, vDSP_Length(n), 0)
        var lo = floorDB, hi: Float = 200
        vDSP_vclip(p, 1, &lo, &hi, p, 1, vDSP_Length(n))
    }

    /// One column in dB (rows values) for the Frequencies or Pitch (EAC) algorithms.
    func column(_ samples: UnsafePointer<Float>, into out: UnsafeMutablePointer<Float>) {
        let p = buf(7)
        if analysis.algorithm == .pitchEAC { eac(of: samples, into: p) } else { power(of: samples, into: p) }
        poolToDB(p, out)
    }

    /// Computes a whole tile: dB values `[row * 256 + column]`. Returns nil if cancelled.
    func computeTile(_ key: SpectrogramTileKey, store: BlockStore, isCancelled: () -> Bool = { false }) -> [Float]? {
        let cols = SpectrogramTileKey.columns, rows = analysis.rows, w = analysis.windowSize
        let reader = SequenceReader(store: store, sequence: key.slice)
        func read(column i: Int) {
            let start = key.centre(ofColumn: i) - Int64(w / 2) - key.lead
            (try? reader.read(from: start, count: w, into: raw)) ?? raw.update(repeating: 0, count: w)
        }
        var out = [Float](repeating: Self.floorDB, count: rows * cols)
        if analysis.algorithm == .reassignment {
            var grid = [Float](repeating: 0, count: rows * cols)
            let m = SpectrogramTileKey.marginColumns(hop: key.hop, analysis: analysis)
            for i in -m..<(cols + m) {
                if i % 16 == 0, isCancelled() { return nil }
                read(column: i)
                grid.withUnsafeMutableBufferPointer { reassign(raw, column: i, hop: key.hop, into: $0.base) }
            }
            grid.withUnsafeMutableBufferPointer { Self.toDB($0.base, rows * cols) }
            return grid
        }
        let col = UnsafeMutablePointer<Float>.allocate(capacity: rows)
        defer { col.deallocate() }
        for i in 0..<cols {
            if i % 16 == 0, isCancelled() { return nil }
            read(column: i)
            column(raw, into: col)
            out.withUnsafeMutableBufferPointer { o in
                var one: Float = 1
                vDSP_vsmul(col, 1, &one, o.base + i, vDSP_Stride(cols), vDSP_Length(rows))
            }
        }
        return out
    }

    /// Accumulates reassigned power of one frame into a rows × 256 power grid.
    private func reassign(_ samples: UnsafePointer<Float>, column i: Int, hop: Double, into grid: UnsafeMutablePointer<Float>) {
        let n = analysis.fftSize, cols = SpectrogramTileKey.columns, rows = analysis.rows, bpr = Double(analysis.binsPerRow)
        let reH = buf(0), imH = buf(1), reT = buf(2), imT = buf(3), reD = buf(4), imD = buf(5)
        transform(samples, window, re: reH, im: imH)
        transform(samples, timeWindow, re: reT, im: imT)
        transform(samples, derivWindow, re: reD, im: imD)
        let binScale = Double(n) / (2 * .pi)
        for k in 0..<(n / 2) {
            let p = reH[k] * reH[k] + imH[k] * imH[k]
            guard p > 1e-12 else { continue }
            let fNum = Double(imD[k] * reH[k] - reD[k] * imH[k])
            let tNum = Double(reT[k] * reH[k] + imT[k] * imH[k])
            let kHat = Double(k) - fNum / Double(p) * binScale
            let tHat = tNum / Double(p)
            let c = i + Int((tHat / hop).rounded())
            let r = Int(((kHat + 0.5) / bpr).rounded(.down))
            guard c >= 0, c < cols, r >= 0, r < rows else { continue }
            grid[r * cols + c] += p * norm
        }
    }
}
