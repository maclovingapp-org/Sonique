import Darwin
import Foundation

/// A read-only, memory-mapped block of Float32 samples. The pointer stays valid for the
/// lifetime of the object, so the audio engine can read it without copying.
public final class SampleBlock: @unchecked Sendable {
    public let id: BlockID
    public let count: Int
    public let samples: UnsafePointer<Float>
    private let mapping: UnsafeMutableRawPointer?
    private let mappedLength: Int
    private let owned: UnsafeMutablePointer<Float>?

    /// Maps `url` read-only.
    init(id: BlockID, url: URL) throws {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw BlockStoreError.missingBlock(id) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw BlockStoreError.missingBlock(id) }
        let length = Int(st.st_size)
        self.id = id
        count = length / MemoryLayout<Float>.size
        mappedLength = length
        if length == 0 {
            mapping = nil
            let p = UnsafeMutablePointer<Float>.allocate(capacity: 1)
            p.initialize(to: 0)
            owned = p
            samples = UnsafePointer(p)
            return
        }
        let m = mmap(nil, length, PROT_READ, MAP_PRIVATE, fd, 0)
        guard let m, m != MAP_FAILED else { throw BlockStoreError.mapFailed(id) }
        owned = nil
        mapping = m
        samples = UnsafePointer(m.assumingMemoryBound(to: Float.self))
    }

    /// An in-memory block (tests, silence).
    init(id: BlockID, copying buffer: UnsafeBufferPointer<Float>) {
        self.id = id
        count = buffer.count
        let p = UnsafeMutablePointer<Float>.allocate(capacity: max(buffer.count, 1))
        if let base = buffer.baseAddress { p.initialize(from: base, count: buffer.count) } else { p.initialize(to: 0) }
        owned = p
        samples = UnsafePointer(p)
        mapping = nil
        mappedLength = 0
    }

    deinit {
        if let mapping { munmap(mapping, mappedLength) }
        owned?.deallocate()
    }

    public var buffer: UnsafeBufferPointer<Float> { UnsafeBufferPointer(start: samples, count: count) }

    /// Hints the kernel to page this range in ahead of playback (prefetch thread).
    public func willNeed(offset: Int, count n: Int) {
        guard let mapping else { return }
        let page = Int(getpagesize())
        let start = (offset * 4) / page * page
        let end = min(mappedLength, (offset + n) * 4)
        guard end > start else { return }
        madvise(mapping + start, end - start, MADV_WILLNEED)
    }
}

/// min / max / RMS of a run of samples.
public struct SummaryEntry: Sendable, Hashable {
    public var min: Float
    public var max: Float
    public var rms: Float

    public init(min: Float, max: Float, rms: Float) {
        self.min = min
        self.max = max
        self.rms = rms
    }

    public static let zero = SummaryEntry(min: 0, max: 0, rms: 0)
}

/// Two-level waveform summary for a block: one entry per 256 samples and per 65 536 samples.
public final class BlockSummary: @unchecked Sendable {
    public static let fineStride = 256
    public static let coarseStride = 65_536
    public let fine: [SummaryEntry]
    public let coarse: [SummaryEntry]

    public init(fine: [SummaryEntry], coarse: [SummaryEntry]) {
        self.fine = fine
        self.coarse = coarse
    }

    /// Builds a summary from raw samples with vDSP.
    public static func compute(_ samples: UnsafeBufferPointer<Float>) -> BlockSummary {
        func level(_ stride: Int) -> [SummaryEntry] {
            let n = samples.count
            guard n > 0, let base = samples.baseAddress else { return [] }
            var out = [SummaryEntry]()
            out.reserveCapacity((n + stride - 1) / stride)
            var i = 0
            while i < n {
                let c = Swift.min(stride, n - i)
                var mn: Float = 0, mx: Float = 0, r: Float = 0
                vDSPMinMaxRMS(base + i, c, &mn, &mx, &r)
                out.append(SummaryEntry(min: mn, max: mx, rms: r))
                i += c
            }
            return out
        }
        return BlockSummary(fine: level(fineStride), coarse: level(coarseStride))
    }

    /// Whether this summary covers a block of `sampleCount` samples (a stale or cut-off summary does not).
    func matches(sampleCount n: Int) -> Bool {
        n >= 0 && fine.count == (n + Self.fineStride - 1) / Self.fineStride && coarse.count == (n + Self.coarseStride - 1) / Self.coarseStride
    }

    private static let magic: UInt32 = 0x5351_534D // "SQSM"

    func encoded() -> Data {
        var d = Data()
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        put(BlockSummary.magic)
        put(UInt32(1))
        put(UInt32(fine.count))
        put(UInt32(coarse.count))
        fine.withUnsafeBytes { d.append(contentsOf: $0) }
        coarse.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

    static func decode(_ d: Data) -> BlockSummary? {
        guard d.count >= 16 else { return nil }
        return d.withUnsafeBytes { raw -> BlockSummary? in
            guard raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self) == magic else { return nil }
            let nf = Int(raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            let nc = Int(raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self))
            let es = MemoryLayout<SummaryEntry>.stride
            guard d.count >= 16 + (nf + nc) * es else { return nil }
            var fine = [SummaryEntry](repeating: .zero, count: nf)
            var coarse = [SummaryEntry](repeating: .zero, count: nc)
            fine.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[16..<(16 + nf * es)])) }
            coarse.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[(16 + nf * es)..<(16 + (nf + nc) * es)])) }
            return BlockSummary(fine: fine, coarse: coarse)
        }
    }
}

import Accelerate

@inline(__always)
func vDSPMinMaxRMS(_ p: UnsafePointer<Float>, _ n: Int, _ mn: inout Float, _ mx: inout Float, _ r: inout Float) {
    vDSP_minv(p, 1, &mn, vDSP_Length(n))
    vDSP_maxv(p, 1, &mx, vDSP_Length(n))
    vDSP_rmsqv(p, 1, &r, vDSP_Length(n))
}
