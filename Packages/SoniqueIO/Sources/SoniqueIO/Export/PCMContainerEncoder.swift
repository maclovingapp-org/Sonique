import Foundation
import SoniqueCore
import SoniqueDSP

/// A format backend of `AudioFileWriter`: receives planar Float32 at the output rate and channel count.
protocol EncoderBackend: AnyObject {
    func encode(_ channels: [UnsafePointer<Float>], frames: Int) throws
    func finish() throws
    func abort()
}

/// Writes WAV (with automatic RF64 above 4 GB, BWF `bext`, RIFF `INFO`, `id3 `) and AIFF/AIFF-C
/// (with NAME/AUTH/(c)/ANNO and `ID3 `) directly, so every header byte is under our control.
final class PCMContainerEncoder: EncoderBackend {
    enum Container { case wav, aiff }

    private let url: URL
    private let handle: FileHandle
    private let container: Container
    private let channels: Int
    private let sampleRate: Double
    private let bits: Int
    private let isFloat: Bool
    private var quantizer: Quantizer?
    private let metadata: ProjectMetadata
    private let chapters: [ChapterMark]
    private let bext: Data?
    private var frames: UInt64 = 0
    private var ints: [Int32] = []
    private var bytes: [UInt8] = []
    private let headerSize: Int
    var forceRF64 = false

    init(url: URL, container: Container, channels: Int, sampleRate: Double, format: ExportSettings.PCMFormat,
         dither: DitherType, metadata: ProjectMetadata, chapters: [ChapterMark]) throws {
        self.url = url
        self.container = container
        self.channels = channels
        self.sampleRate = sampleRate
        bits = format.bitDepth
        isFloat = format.isFloat
        quantizer = format.isFloat ? nil : Quantizer(bits: format.bitDepth, dither: dither, channels: channels, sampleRate: sampleRate)
        self.metadata = metadata
        self.chapters = chapters
        bext = container == .wav ? RIFFMetadata.bext(metadata) : nil
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw SoniqueIOError.writeFailed(url.lastPathComponent) }
        handle = try FileHandle(forWritingTo: url)
        let placeholder = container == .wav
            ? WAVLayout.header(channels: channels, sampleRate: sampleRate, bits: bits, isFloat: isFloat, dataSize: 0, bext: bext)
            : AIFFLayout.header(channels: channels, sampleRate: sampleRate, bits: bits, isFloat: isFloat, frames: 0, trailingSize: 0)
        headerSize = placeholder.count
        try handle.write(contentsOf: placeholder)
    }

    func encode(_ input: [UnsafePointer<Float>], frames n: Int) throws {
        guard n > 0 else { return }
        let bytesPerSample = bits / 8
        let count = n * channels
        if bytes.count < count * bytesPerSample { bytes = [UInt8](repeating: 0, count: count * bytesPerSample) }
        let big = container == .aiff
        if isFloat {
            bytes.withUnsafeMutableBufferPointer { out in
                for c in 0..<channels {
                    for i in 0..<n {
                        let v = input[c][i].bitPattern
                        let o = (i * channels + c) * 4
                        for k in 0..<4 { out[o + k] = UInt8((v >> UInt32(big ? 24 - 8 * k : 8 * k)) & 0xFF) }
                    }
                }
            }
        } else {
            if ints.count < count { ints = [Int32](repeating: 0, count: count) }
            ints.withUnsafeMutableBufferPointer { buf in
                for c in 0..<channels { quantizer?.quantize(input[c], channel: c, count: n, into: buf.base + c, step: channels) }
            }
            bytes.withUnsafeMutableBufferPointer { out in
                ints.withUnsafeBufferPointer { src in
                    for i in 0..<count {
                        let v = UInt32(bitPattern: src[i])
                        let o = i * bytesPerSample
                        for k in 0..<bytesPerSample {
                            out[o + k] = UInt8((v >> UInt32(big ? 8 * (bytesPerSample - 1 - k) : 8 * k)) & 0xFF)
                        }
                    }
                }
            }
        }
        try handle.write(contentsOf: Data(bytes.prefix(count * bytesPerSample)))
        frames += UInt64(n)
    }

    func finish() throws {
        let dataSize = frames * UInt64(channels * bits / 8)
        if dataSize & 1 == 1 { try handle.write(contentsOf: Data([0])) }
        var trailing = Data()
        let id3 = ID3Writer.tag(metadata, chapters: chapters)
        switch container {
        case .wav:
            let info = RIFFMetadata.infoList(metadata)
            if !info.isEmpty { trailing.append(WAVLayout.chunk("LIST", info)) }
            if !id3.isEmpty { trailing.append(WAVLayout.chunk("id3 ", id3)) }
        case .aiff:
            guard dataSize < UInt64(UInt32.max) - 1024 else { throw SoniqueIOError.writeFailed("AIFF files are limited to 4 GB") }
            trailing.append(RIFFMetadata.aiffTextChunks(metadata))
            if !id3.isEmpty {
                var w = ByteWriter()
                w.fourCC("ID3 ")
                w.u32be(UInt32(id3.count))
                w.bytes(id3)
                if id3.count & 1 == 1 { w.u8(0) }
                trailing.append(w.data)
            }
        }
        try handle.write(contentsOf: trailing)
        let header = container == .wav
            ? WAVLayout.header(channels: channels, sampleRate: sampleRate, bits: bits, isFloat: isFloat, dataSize: dataSize,
                               trailingSize: UInt64(trailing.count), bext: bext, forceRF64: forceRF64)
            : AIFFLayout.header(channels: channels, sampleRate: sampleRate, bits: bits, isFloat: isFloat, frames: frames,
                                trailingSize: UInt64(trailing.count))
        precondition(header.count == headerSize)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: header)
        try handle.close()
    }

    func abort() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }
}
