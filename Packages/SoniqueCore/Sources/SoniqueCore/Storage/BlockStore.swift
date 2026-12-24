import CryptoKit
import Foundation
import os
import Synchronization

public enum BlockStoreError: Error, LocalizedError {
    case missingBlock(BlockID)
    case mapFailed(BlockID)
    case damagedBlock(BlockID)
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .missingBlock(id): "Audio data block \(id.hex.prefix(8))… is missing from the project."
        case let .mapFailed(id): "Could not read audio data block \(id.hex.prefix(8))…."
        case let .damagedBlock(id): "Audio data block \(id.hex.prefix(8))… is damaged (shorter than it should be)."
        case let .writeFailed(msg): "Could not write audio data: \(msg)"
        }
    }
}

/// Content-addressed storage of immutable Float32 sample blocks.
///
/// Layout: `<root>/Blocks/<shard>/<hash>.blk` (raw little-endian Float32) and a sibling
/// `.sum` summary pyramid. New blocks are written to the working directory; blocks of an
/// opened package are read in place from read-only roots. Thread-safe.
public final class BlockStore: @unchecked Sendable {
    /// Maximum samples per block (per channel).
    public static let maxBlockSamples = 1 << 20

    public let workingDirectory: URL
    private let state = Mutex(State())
    private static let log = Logger(subsystem: "com.macloving.sonique", category: "BlockStore")

    private struct State {
        var readRoots: [URL] = []
        var cache: [BlockID: SampleBlock] = [:]
        var cacheOrder: [BlockID] = []
        var summaries: [BlockID: BlockSummary] = [:]
        var summaryOrder: [BlockID] = []
        var cacheLimit = 2048
        /// Blocks a save is copying right now (count per block); garbage collection leaves them alone.
        var exporting: [BlockID: Int] = [:]
    }

    /// - Parameter workingDirectory: directory that will contain `Blocks/`.
    public init(workingDirectory: URL) throws {
        self.workingDirectory = workingDirectory
        try FileManager.default.createDirectory(at: workingDirectory.appending(path: "Blocks"), withIntermediateDirectories: true)
    }

    /// A store in a fresh temporary directory (tests, untitled documents).
    public static func temporary() throws -> BlockStore {
        let dir = FileManager.default.temporaryDirectory.appending(path: "Sonique-\(UUID().uuidString)")
        return try BlockStore(workingDirectory: dir)
    }

    /// Adds a package directory whose `Blocks/` should be searched for existing blocks.
    public func addReadRoot(_ url: URL) {
        state.withLock { s in
            if !s.readRoots.contains(url) { s.readRoots.insert(url, at: 0) }
        }
    }

    public func removeReadRoot(_ url: URL) {
        state.withLock { $0.readRoots.removeAll { $0 == url } }
    }

    /// Shrinks the mapping cache (memory-pressure response).
    public func trimCaches(keeping n: Int = 64) {
        state.withLock { s in
            while s.cacheOrder.count > n {
                let id = s.cacheOrder.removeFirst()
                s.cache[id] = nil
            }
            while s.summaryOrder.count > n * 4 {
                let id = s.summaryOrder.removeFirst()
                s.summaries[id] = nil
            }
        }
    }

    // MARK: Paths

    static func relativePath(_ id: BlockID, ext: String) -> String { "Blocks/\(id.shard)/\(id.hex).\(ext)" }

    /// First existing file for a block (working directory, then read roots).
    public func fileURL(for id: BlockID, ext: String = "blk") -> URL? {
        let rel = BlockStore.relativePath(id, ext: ext)
        let w = workingDirectory.appending(path: rel)
        if FileManager.default.fileExists(atPath: w.path) { return w }
        let roots = state.withLock { $0.readRoots }
        for r in roots {
            let u = r.appending(path: rel)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    public func contains(_ id: BlockID) -> Bool { id.isSilence || fileURL(for: id) != nil }

    // MARK: Writing

    /// Hash of raw sample bytes.
    public static func hash(_ samples: UnsafeBufferPointer<Float>) -> BlockID {
        let digest = SHA256.hash(data: UnsafeRawBufferPointer(samples))
        return BlockID(hex: digest.prefix(16).map { String(format: "%02x", $0) }.joined())
    }

    /// Stores up to `maxBlockSamples` samples as one block, deduplicating by content.
    public func writeBlock(_ samples: UnsafeBufferPointer<Float>) throws -> BlockRef {
        precondition(samples.count <= BlockStore.maxBlockSamples)
        guard samples.count > 0 else { return BlockRef(id: .silence, count: 0) }
        // All-zero blocks become free silence.
        if VectorPeak.isSilent(samples) { return BlockRef(id: .silence, count: samples.count) }
        let id = BlockStore.hash(samples)
        if fileURL(for: id) == nil {
            let url = workingDirectory.appending(path: BlockStore.relativePath(id, ext: "blk"))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tmp = url.appendingPathExtension("tmp-\(UUID().uuidString.prefix(8))")
            do {
                try Data(buffer: samples).write(to: tmp)
                let summary = BlockSummary.compute(samples)
                try summary.encoded().write(to: url.deletingPathExtension().appendingPathExtension("sum"), options: .atomic)
                do {
                    try FileManager.default.moveItem(at: tmp, to: url)
                } catch where FileManager.default.fileExists(atPath: url.path) {
                    // Another thread stored identical content first (content-addressed): keep theirs.
                    try? FileManager.default.removeItem(at: tmp)
                }
                state.withLock { s in
                    s.summaries[id] = summary
                    s.summaryOrder.append(id)
                }
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                throw BlockStoreError.writeFailed(error.localizedDescription)
            }
        }
        return BlockRef(id: id, count: samples.count)
    }

    /// Stores an arbitrary-length buffer as a sequence of blocks.
    public func writeSequence(_ samples: UnsafeBufferPointer<Float>) throws -> SampleSequence {
        var seq = SampleSequence()
        var pos = 0
        while pos < samples.count {
            let n = min(BlockStore.maxBlockSamples, samples.count - pos)
            seq.append(try writeBlock(UnsafeBufferPointer(rebasing: samples[pos..<(pos + n)])))
            pos += n
        }
        return seq
    }

    public func writeSequence(_ samples: [Float]) throws -> SampleSequence {
        try samples.withUnsafeBufferPointer { try writeSequence($0) }
    }

    // MARK: Reading

    /// The mapped block (cached).
    public func block(_ id: BlockID) throws -> SampleBlock {
        if let b = state.withLock({ $0.cache[id] }) { return b }
        guard let url = fileURL(for: id) else { throw BlockStoreError.missingBlock(id) }
        let b = try SampleBlock(id: id, url: url)
        state.withLock { s in
            if s.cache[id] == nil {
                s.cache[id] = b
                s.cacheOrder.append(id)
                if s.cacheOrder.count > s.cacheLimit {
                    let old = s.cacheOrder.removeFirst()
                    s.cache[old] = nil
                }
            }
        }
        return b
    }

    /// The waveform summary of a block (computed and saved if missing).
    public func summary(_ id: BlockID) throws -> BlockSummary {
        if let s = state.withLock({ $0.summaries[id] }) { return s }
        let summary: BlockSummary
        if let url = fileURL(for: id, ext: "sum"), let d = try? Data(contentsOf: url, options: .mappedIfSafe), let s = BlockSummary.decode(d),
           s.matches(sampleCount: sampleCount(of: id)) {
            summary = s
        } else {
            let b = try block(id)
            summary = BlockSummary.compute(b.buffer)
            let url = workingDirectory.appending(path: BlockStore.relativePath(id, ext: "sum"))
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? summary.encoded().write(to: url)
        }
        state.withLock { s in
            s.summaries[id] = summary
            s.summaryOrder.append(id)
            if s.summaryOrder.count > 8192 {
                let old = s.summaryOrder.removeFirst()
                s.summaries[old] = nil
            }
        }
        return summary
    }

    /// Samples stored for a block, from its file size (-1 when the file is missing).
    private func sampleCount(of id: BlockID) -> Int {
        var st = stat()
        guard let url = fileURL(for: id), stat(url.path, &st) == 0 else { return -1 }
        return Int(st.st_size) / MemoryLayout<Float>.stride
    }

    // MARK: Maintenance

    /// Blocks stored in the working directory.
    public func workingBlockIDs() -> Set<BlockID> {
        let base = workingDirectory.appending(path: "Blocks")
        guard let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return [] }
        var out = Set<BlockID>()
        for case let url as URL in e where url.pathExtension == "blk" {
            out.insert(BlockID(hex: url.deletingPathExtension().lastPathComponent))
        }
        return out
    }

    /// Deletes working-directory blocks not in `reachable`. Returns bytes freed.
    @discardableResult
    public func collectGarbage(reachable: Set<BlockID>) -> Int64 {
        var freed: Int64 = 0
        let exporting = state.withLock { Set($0.exporting.keys) }
        for id in workingBlockIDs() where !reachable.contains(id) && !exporting.contains(id) {
            for ext in ["blk", "sum"] {
                let u = workingDirectory.appending(path: BlockStore.relativePath(id, ext: ext))
                if let size = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize { freed += Int64(size) }
                try? FileManager.default.removeItem(at: u)
            }
            state.withLock { s in
                s.cache[id] = nil
                s.summaries[id] = nil
            }
        }
        if freed > 0 { BlockStore.log.info("GC freed \(freed) bytes") }
        return freed
    }

    /// Bytes used by the given blocks on disk.
    public func diskSize(of ids: Set<BlockID>) -> Int64 {
        ids.reduce(0) { total, id in
            guard let u = fileURL(for: id), let s = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return total }
            return total + Int64(s)
        }
    }

    /// Clones (APFS copy-on-write) every block in `ids` into `<package>/Blocks`.
    public func export(_ ids: Set<BlockID>, toPackage package: URL) throws {
        let fm = FileManager.default
        state.withLock { s in for id in ids { s.exporting[id, default: 0] += 1 } }
        defer {
            state.withLock { s in
                for id in ids {
                    let n = (s.exporting[id] ?? 1) - 1
                    s.exporting[id] = n > 0 ? n : nil
                }
            }
        }
        for id in ids {
            for ext in ["blk", "sum"] {
                let rel = BlockStore.relativePath(id, ext: ext)
                let dst = package.appending(path: rel)
                if fm.fileExists(atPath: dst.path) { continue }
                guard let src = fileURL(for: id, ext: ext) else {
                    if ext == "blk" { throw BlockStoreError.missingBlock(id) }
                    continue
                }
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: src, to: dst)
            }
        }
    }
}

enum VectorPeak {
    static func isSilent(_ s: UnsafeBufferPointer<Float>) -> Bool {
        guard let b = s.baseAddress, s.count > 0 else { return true }
        var m: Float = 0
        vDSP_maxmgv(b, 1, &m, vDSP_Length(s.count))
        return m == 0
    }
}

import Accelerate
