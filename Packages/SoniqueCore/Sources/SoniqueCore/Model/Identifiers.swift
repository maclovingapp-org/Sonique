import Foundation

/// Content address of an immutable sample block: 128 bits of SHA-256, as 32 lowercase hex chars.
public struct BlockID: Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public let hex: String

    public init(hex: String) { self.hex = hex }

    /// Reserved ID meaning "digital silence" — never stored on disk.
    public static let silence = BlockID(hex: String(repeating: "0", count: 32))

    public var isSilence: Bool { self == .silence }
    public var description: String { hex }
    /// First two characters, used as the shard directory name.
    public var shard: String { String(hex.prefix(2)) }

    /// The ID becomes a file name, so anything but 32 lowercase hex digits (say, "../…") is refused.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        let s = try c.decode(String.self)
        guard s.utf8.count == 32, s.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid audio block ID.")
        }
        hex = s
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(hex)
    }

    public static func < (a: BlockID, b: BlockID) -> Bool { a.hex < b.hex }
}

/// A contiguous range inside one block.
public struct BlockRef: Hashable, Codable, Sendable {
    public var id: BlockID
    public var offset: Int
    public var count: Int

    public init(id: BlockID, offset: Int = 0, count: Int) {
        self.id = id
        self.offset = offset
        self.count = count
    }

    // Compact JSON: ["hash", offset, count]
    public init(from decoder: any Decoder) throws {
        var c = try decoder.unkeyedContainer()
        id = try c.decode(BlockID.self)
        offset = try c.decode(Int.self)
        count = try c.decode(Int.self)
        // Blocks are read through raw pointers: a range must be possible before it is trusted.
        guard offset >= 0, count >= 0, offset <= SampleSequence.maximumLength, count <= SampleSequence.maximumLength else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid audio block range.")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(id)
        try c.encode(offset)
        try c.encode(count)
    }
}

/// An immutable-by-reference list of block ranges forming one channel of audio.
public struct SampleSequence: Hashable, Codable, Sendable {
    public private(set) var blocks: [BlockRef]
    public private(set) var length: Int64

    public init(blocks: [BlockRef] = []) {
        self.blocks = blocks
        length = blocks.reduce(0) { $0 + Int64($1.count) }
    }

    /// Longest sequence a file may describe (centuries of audio; keeps sample arithmetic far from overflow).
    static let maximumLength = 1 << 50

    private enum CodingKeys: String, CodingKey { case blocks, length }

    /// The length is recomputed from the blocks, never taken from the file.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blocks = try c.decode([BlockRef].self, forKey: .blocks)
        length = 0
        for r in blocks {
            length += Int64(r.count)
            guard length <= Int64(Self.maximumLength) else {
                throw DecodingError.dataCorruptedError(forKey: .blocks, in: c, debugDescription: "The audio is impossibly long.")
            }
        }
    }

    public static let empty = SampleSequence()

    /// `length` samples of digital silence (no storage).
    public static func silence(length: Int64) -> SampleSequence {
        var refs = [BlockRef]()
        var remaining = length
        while remaining > 0 {
            let n = Int(min(remaining, Int64(BlockStore.maxBlockSamples)))
            refs.append(BlockRef(id: .silence, count: n))
            remaining -= Int64(n)
        }
        return SampleSequence(blocks: refs)
    }

    public mutating func append(_ ref: BlockRef) {
        guard ref.count > 0 else { return }
        // Merge adjacent ranges of the same block (and consecutive silence).
        if var last = blocks.last, last.id == ref.id, ref.id.isSilence || last.offset + last.count == ref.offset,
           ref.id.isSilence ? last.count + ref.count <= BlockStore.maxBlockSamples : true {
            last.count += ref.count
            blocks[blocks.count - 1] = last
        } else {
            blocks.append(ref)
        }
        length += Int64(ref.count)
    }

    public mutating func append(contentsOf other: SampleSequence) {
        for r in other.blocks { append(r) }
    }

    public static func + (a: SampleSequence, b: SampleSequence) -> SampleSequence {
        var s = a
        s.append(contentsOf: b)
        return s
    }

    /// The sub-sequence `[start, start + count)`, clamped to bounds.
    public func slice(from start: Int64, count: Int64) -> SampleSequence {
        let s = max(0, min(start, length))
        let e = max(s, min(start + count, length))
        guard e > s else { return .empty }
        var out = SampleSequence()
        var pos: Int64 = 0
        for r in blocks {
            let rs = pos, re = pos + Int64(r.count)
            pos = re
            if re <= s { continue }
            if rs >= e { break }
            let a = max(s, rs) - rs
            let b = min(e, re) - rs
            out.append(BlockRef(id: r.id, offset: r.offset + Int(a), count: Int(b - a)))
        }
        return out
    }

    /// Replaces `[start, start+count)` with `replacement`.
    public func replacing(from start: Int64, count: Int64, with replacement: SampleSequence) -> SampleSequence {
        slice(from: 0, count: start) + replacement + slice(from: start + count, count: length - start - count)
    }

    /// All distinct stored block IDs referenced (excluding silence).
    public var blockIDs: Set<BlockID> { Set(blocks.lazy.map(\.id).filter { !$0.isSilence }) }
}

public typealias TrackID = UUID
public typealias ClipID = UUID
public typealias LabelID = UUID
