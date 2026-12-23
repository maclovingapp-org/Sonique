import Accelerate
import Foundation
@preconcurrency import Metal
import SoniqueCore
import SoniqueDSP

/// The parts of `SpectrogramSettings` that change the computed spectrum. Gain, range,
/// high-boost, scale, min/max frequency and colormap are applied in the fragment shader, so
/// changing them is instant and never recomputes tiles.
public struct SpectrogramAnalysis: Hashable, Sendable {
    public var algorithm: SpectrogramSettings.Algorithm
    /// Analysis window length (8…32768, power of two).
    public var windowSize: Int
    public var window: WindowFunction
    /// FFT size = windowSize × zeroPadding.
    public var zeroPadding: Int

    /// Largest texture height; bins above it are max-pooled into rows.
    static let maxRows = 16_384

    public init(algorithm: SpectrogramSettings.Algorithm = .frequencies, windowSize: Int = 2048, window: WindowFunction = .hann, zeroPadding: Int = 1) {
        self.algorithm = algorithm
        self.windowSize = RealFFT.nextPowerOfTwo(min(max(windowSize, 8), 32_768))
        self.window = window
        self.zeroPadding = RealFFT.nextPowerOfTwo(min(max(zeroPadding, 1), 16))
    }

    public init(_ settings: SpectrogramSettings) {
        self.init(algorithm: settings.algorithm, windowSize: settings.windowSize, window: settings.window, zeroPadding: settings.zeroPadding)
    }

    public var fftSize: Int { windowSize * zeroPadding }
    /// Rows stored per column (bins 0 ..< fftSize/2, pooled to ≤ 16 384).
    public var rows: Int { min(fftSize / 2, Self.maxRows) }
    public var binsPerRow: Int { (fftSize / 2) / rows }
}

/// Identity of one 256-column spectrogram tile. Keyed by the *content* it analyses (a slice
/// of the sequence, plus leading zeros before the start of the audio), the column spacing and
/// the analysis settings — so identical audio anywhere shares tiles and edits elsewhere never
/// invalidate them.
public struct SpectrogramTileKey: Hashable, Sendable {
    public static let columns = 256

    /// Samples analysed by this tile's columns (and their windows).
    public let slice: SampleSequence
    /// Zero samples before `slice` in the tile's virtual signal.
    public let lead: Int64
    /// Source samples per column (a power of two, ≥ 1/8).
    public let hop: Double
    public let analysis: SpectrogramAnalysis

    /// Key for tile `index` of `sequence` at column spacing `hop`.
    public init(sequence: SampleSequence, index: Int, hop: Double, analysis: SpectrogramAnalysis) {
        let pad = Self.padding(hop: hop, analysis: analysis)
        let start = Int64((Double(index * Self.columns) * hop).rounded(.down)) - pad
        let end = Int64((Double((index + 1) * Self.columns) * hop).rounded(.down)) + pad
        let s = max(start, 0)
        slice = sequence.slice(from: s, count: max(end - s, 0))
        lead = s - start
        self.hop = hop
        self.analysis = analysis
    }

    /// Reassignment moves energy up to half a window in time; neighbouring columns are analysed too.
    static func marginColumns(hop: Double, analysis: SpectrogramAnalysis) -> Int {
        guard analysis.algorithm == .reassignment else { return 0 }
        return min(8, Int((Double(analysis.windowSize) / (2 * hop)).rounded(.up)))
    }

    static func padding(hop: Double, analysis: SpectrogramAnalysis) -> Int64 {
        Int64(analysis.windowSize / 2 + 1) + Int64((Double(marginColumns(hop: hop, analysis: analysis)) * hop).rounded(.up))
    }

    var padding: Int64 { Self.padding(hop: hop, analysis: analysis) }

    /// Virtual-signal index of the sample at the centre of column `i` (may be outside 0..<256 for margins).
    func centre(ofColumn i: Int) -> Int64 {
        padding + Int64(((Double(i) + 0.5) * hop).rounded(.down))
    }
}

/// A computed tile: magnitudes in dB (row = frequency bin group, column = time), uploaded to an
/// R16Float texture when a Metal device is available.
public final class SpectrogramTile: @unchecked Sendable {
    public let key: SpectrogramTileKey
    public let rows: Int
    /// dB values `[row * 256 + column]`; kept only when there is no GPU texture.
    public let values: [Float]?
    /// 256 × rows, `.r16Float`, immutable after creation.
    public let texture: (any MTLTexture)?

    init(key: SpectrogramTileKey, values: [Float], device: (any MTLDevice)?) {
        self.key = key
        rows = key.analysis.rows
        if let device, let tex = Self.makeTexture(values, rows: rows, device: device) {
            texture = tex
            self.values = nil
        } else {
            texture = nil
            self.values = values
        }
    }

    /// Bytes held by this tile.
    public var byteSize: Int { texture != nil ? rows * SpectrogramTileKey.columns * 2 : (values?.count ?? 0) * 4 }

    private static func makeTexture(_ values: [Float], rows: Int, device: any MTLDevice) -> (any MTLTexture)? {
        let cols = SpectrogramTileKey.columns
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: cols, height: rows, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        var half = [UInt16](repeating: 0, count: values.count)
        values.withUnsafeBufferPointer { src in
            half.withUnsafeMutableBufferPointer { dst in
                var s = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src.base), height: 1, width: vImagePixelCount(values.count), rowBytes: values.count * 4)
                var o = vImage_Buffer(data: dst.base, height: 1, width: vImagePixelCount(values.count), rowBytes: values.count * 2)
                _ = vImageConvert_PlanarFtoPlanar16F(&s, &o, vImage_Flags(kvImageNoFlags))
            }
        }
        half.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake2D(0, 0, cols, rows), mipmapLevel: 0, withBytes: raw.base, bytesPerRow: cols * 2)
        }
        return tex
    }
}
