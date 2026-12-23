import COgg
import CVorbis
import Foundation
import SoniqueCore

/// Ogg Vorbis encoding with libvorbisenc (VBR quality 0–10) and Vorbis comments.
final class VorbisEncoder: EncoderBackend {
    private let url: URL
    private let handle: FileHandle
    private let channels: Int
    private let order: [Int]
    private let info = UnsafeMutablePointer<vorbis_info>.allocate(capacity: 1)
    private let comment = UnsafeMutablePointer<vorbis_comment>.allocate(capacity: 1)
    private let dsp = UnsafeMutablePointer<vorbis_dsp_state>.allocate(capacity: 1)
    private let block = UnsafeMutablePointer<vorbis_block>.allocate(capacity: 1)
    private let packet = UnsafeMutablePointer<ogg_packet>.allocate(capacity: 1)
    private let ogg: OggPageWriter

    init(url: URL, settings s: ExportSettings, channels: Int, sampleRate: Double, metadata: ProjectMetadata, chapters: [ChapterMark]) throws {
        self.url = url
        self.channels = channels
        order = VorbisChannelOrder.wavToVorbis(channels)
        vorbis_info_init(info)
        let quality = Float(min(max(s.vorbisQuality, 0), 10) / 10)
        guard vorbis_encode_init_vbr(info, Int(channels), Int(sampleRate), quality) == 0 else {
            vorbis_info_clear(info)
            VorbisEncoder.deallocate(info, comment, dsp, block, packet)
            throw SoniqueIOError.invalidSettings("Vorbis cannot encode \(channels) channels at \(Int(sampleRate)) Hz")
        }
        vorbis_comment_init(comment)
        for (k, v) in VorbisComments.fields(for: metadata, chapters: chapters) { vorbis_comment_add_tag(comment, k, v) }
        vorbis_analysis_init(dsp, info)
        vorbis_block_init(dsp, block)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw SoniqueIOError.writeFailed(url.lastPathComponent) }
        handle = try FileHandle(forWritingTo: url)
        ogg = OggPageWriter(handle: handle, serial: Int32.random(in: 1...Int32.max))
        var header = ogg_packet(), headerComment = ogg_packet(), headerCode = ogg_packet()
        vorbis_analysis_headerout(dsp, comment, &header, &headerComment, &headerCode)
        try ogg.write(packet: &header, flush: true)
        try ogg.write(packet: &headerComment)
        try ogg.write(packet: &headerCode, flush: true)
    }

    deinit {
        vorbis_block_clear(block)
        vorbis_dsp_clear(dsp)
        vorbis_comment_clear(comment)
        vorbis_info_clear(info)
        VorbisEncoder.deallocate(info, comment, dsp, block, packet)
    }

    private static func deallocate(_ i: UnsafeMutablePointer<vorbis_info>, _ c: UnsafeMutablePointer<vorbis_comment>,
                                   _ d: UnsafeMutablePointer<vorbis_dsp_state>, _ b: UnsafeMutablePointer<vorbis_block>,
                                   _ p: UnsafeMutablePointer<ogg_packet>) {
        i.deallocate()
        c.deallocate()
        d.deallocate()
        b.deallocate()
        p.deallocate()
    }

    func encode(_ input: [UnsafePointer<Float>], frames n: Int) throws {
        var pos = 0
        while pos < n {
            let count = min(n - pos, 4096)
            guard let buffer = vorbis_analysis_buffer(dsp, Int32(count)) else { throw SoniqueIOError.writeFailed("Vorbis buffer") }
            for c in 0..<channels {
                guard let dst = buffer[order[c]] else { continue }
                dst.update(from: input[c] + pos, count: count)
            }
            vorbis_analysis_wrote(dsp, Int32(count))
            try drain()
            pos += count
        }
    }

    private func drain() throws {
        while vorbis_analysis_blockout(dsp, block) == 1 {
            vorbis_analysis(block, nil)
            vorbis_bitrate_addblock(block)
            while vorbis_bitrate_flushpacket(dsp, packet) == 1 {
                try ogg.write(packet: packet)
            }
        }
    }

    func finish() throws {
        vorbis_analysis_wrote(dsp, 0)
        try drain()
        try handle.close()
    }

    func abort() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }
}
