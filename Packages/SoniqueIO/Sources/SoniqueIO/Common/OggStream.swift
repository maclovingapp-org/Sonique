import COgg
import Foundation

/// Demultiplexes the first logical bitstream of an Ogg file into packets (libogg).
final class OggPacketReader {
    struct Packet {
        var data: Data
        var granule: Int64
        var isEndOfStream: Bool
    }

    private let handle: FileHandle
    private let sync = UnsafeMutablePointer<ogg_sync_state>.allocate(capacity: 1)
    private let stream = UnsafeMutablePointer<ogg_stream_state>.allocate(capacity: 1)
    private let page = UnsafeMutablePointer<ogg_page>.allocate(capacity: 1)
    private let packet = UnsafeMutablePointer<ogg_packet>.allocate(capacity: 1)
    private var serial: Int32?
    private var eof = false
    private(set) var bytesRead: Int64 = 0
    let fileSize: Int64

    init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        fileSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        ogg_sync_init(sync)
    }

    deinit {
        if serial != nil { ogg_stream_clear(stream) }
        ogg_sync_clear(sync)
        sync.deallocate()
        stream.deallocate()
        page.deallocate()
        packet.deallocate()
        try? handle.close()
    }

    /// The next packet of the first logical stream, or nil at end of file.
    func next() throws -> Packet? {
        while true {
            if serial != nil {
                let r = ogg_stream_packetout(stream, packet)
                if r == 1 {
                    let p = packet.pointee
                    let data = p.packet.map { Data(bytes: $0, count: p.bytes) } ?? Data()
                    return Packet(data: data, granule: p.granulepos, isEndOfStream: p.e_o_s != 0)
                }
                // r == -1 is a gap (lost data); keep reading.
            }
            if ogg_sync_pageout(sync, page) == 1 {
                let s = ogg_page_serialno(page)
                if serial == nil {
                    ogg_stream_init(stream, s)
                    serial = s
                }
                if s == serial { ogg_stream_pagein(stream, page) }
                continue
            }
            if eof { return nil }
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty {
                eof = true
                continue
            }
            bytesRead += Int64(chunk.count)
            guard let buffer = ogg_sync_buffer(sync, chunk.count) else { throw SoniqueIOError.corrupt("Ogg buffer") }
            chunk.withUnsafeBytes { raw in
                if let base = raw.baseAddress { buffer.update(from: base.assumingMemoryBound(to: CChar.self), count: chunk.count) }
            }
            ogg_sync_wrote(sync, chunk.count)
        }
    }

    /// Granule position of the last page in the file (total length for Opus/Vorbis), or nil.
    static func lastGranule(url: URL) -> Int64? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd() else { return nil }
        let window = min(size, 256 * 1024)
        try? h.seek(toOffset: size - window)
        guard let tail = try? h.readToEnd() else { return nil }
        let bytes = [UInt8](tail)
        var i = bytes.count - 27
        while i >= 0 {
            if bytes[i] == 0x4F, bytes[i + 1] == 0x67, bytes[i + 2] == 0x67, bytes[i + 3] == 0x53 {
                var g: UInt64 = 0
                for k in 0..<8 { g |= UInt64(bytes[i + 6 + k]) << UInt64(8 * k) }
                let granule = Int64(bitPattern: g)
                if granule >= 0 { return granule }
            }
            i -= 1
        }
        return nil
    }
}

/// Multiplexes packets into Ogg pages (libogg) and writes them to a file.
final class OggPageWriter {
    private let stream = UnsafeMutablePointer<ogg_stream_state>.allocate(capacity: 1)
    private let page = UnsafeMutablePointer<ogg_page>.allocate(capacity: 1)
    private let handle: FileHandle
    private var packetNumber: Int64 = 0

    init(handle: FileHandle, serial: Int32) {
        self.handle = handle
        ogg_stream_init(stream, serial)
    }

    deinit {
        ogg_stream_clear(stream)
        stream.deallocate()
        page.deallocate()
    }

    /// Adds a packet. `flush` forces a page boundary after it (header packets).
    func write(_ data: Data, granule: Int64, bos: Bool = false, eos: Bool = false, flush: Bool = false) throws {
        try data.withUnsafeBytes { raw in
            var p = ogg_packet()
            p.packet = UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress)
            p.bytes = raw.count
            p.b_o_s = bos ? 1 : 0
            p.e_o_s = eos ? 1 : 0
            p.granulepos = granule
            p.packetno = packetNumber
            packetNumber += 1
            guard ogg_stream_packetin(stream, &p) == 0 else { throw SoniqueIOError.writeFailed("Ogg packet") }
        }
        if flush || eos {
            while ogg_stream_flush(stream, page) != 0 { try writePage() }
        } else {
            while ogg_stream_pageout(stream, page) != 0 { try writePage() }
        }
    }

    /// Adds a packet produced by libvorbis (granule and end-of-stream flag already set).
    func write(packet: UnsafeMutablePointer<ogg_packet>, flush: Bool = false) throws {
        guard ogg_stream_packetin(stream, packet) == 0 else { throw SoniqueIOError.writeFailed("Ogg packet") }
        packetNumber += 1
        if flush || packet.pointee.e_o_s != 0 {
            while ogg_stream_flush(stream, page) != 0 { try writePage() }
        } else {
            while ogg_stream_pageout(stream, page) != 0 { try writePage() }
        }
    }

    private func writePage() throws {
        let p = page.pointee
        var d = Data(capacity: p.header_len + p.body_len)
        if let h = p.header { d.append(h, count: p.header_len) }
        if let b = p.body { d.append(b, count: p.body_len) }
        try handle.write(contentsOf: d)
    }
}
