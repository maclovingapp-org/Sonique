import CLame
import Foundation
import SoniqueCore

/// MP3 encoding with LAME: CBR/ABR/VBR, joint stereo, ID3v2.4 tag (APIC, CHAP/CTOC) at the front and the
/// Xing/LAME info frame rewritten after encoding so players report the right duration and gapless info.
final class LameEncoder: EncoderBackend {
    private let url: URL
    private let handle: FileHandle
    private let lame: OpaquePointer
    private let channels: Int
    private let tagSize: Int
    private var mp3: [UInt8] = []

    init(url: URL, settings s: ExportSettings, channels: Int, sampleRate: Double, metadata: ProjectMetadata, chapters: [ChapterMark]) throws {
        guard let gf = lame_init() else { throw SoniqueIOError.encoderUnavailable("MP3") }
        lame = gf
        self.url = url
        self.channels = channels
        lame_set_in_samplerate(gf, Int32(sampleRate))
        lame_set_out_samplerate(gf, Int32(sampleRate))
        lame_set_num_channels(gf, Int32(channels))
        if channels == 1 {
            lame_set_mode(gf, MONO)
        } else {
            lame_set_mode(gf, s.mp3ChannelMode == .stereo ? STEREO : JOINT_STEREO)
        }
        switch s.mp3Mode {
        case .cbr:
            lame_set_VBR(gf, vbr_off)
            lame_set_brate(gf, Int32(s.mp3Bitrate))
        case .abr:
            lame_set_VBR(gf, vbr_abr)
            lame_set_VBR_mean_bitrate_kbps(gf, Int32(s.mp3Bitrate))
        case .vbr:
            lame_set_VBR(gf, vbr_default)
            lame_set_VBR_quality(gf, Float(min(max(s.mp3VBRQuality, 0), 9)))
        }
        lame_set_quality(gf, 2)
        lame_set_bWriteVbrTag(gf, 1)
        lame_set_write_id3tag_automatic(gf, 0)
        guard lame_init_params(gf) >= 0 else {
            lame_close(gf)
            throw SoniqueIOError.invalidSettings("LAME rejected \(Int(sampleRate)) Hz / \(s.mp3Bitrate) kbit/s")
        }
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            lame_close(gf)
            throw SoniqueIOError.writeFailed(url.lastPathComponent)
        }
        handle = try FileHandle(forWritingTo: url)
        let tag = ID3Writer.tag(metadata, chapters: chapters, padding: 512)
        tagSize = tag.count
        try handle.write(contentsOf: tag)
    }

    deinit { lame_close(lame) }

    func encode(_ input: [UnsafePointer<Float>], frames n: Int) throws {
        var pos = 0
        while pos < n {
            let count = min(n - pos, 65_536)
            let capacity = count * 5 / 4 + 7200
            if mp3.count < capacity { mp3 = [UInt8](repeating: 0, count: capacity) }
            let left = input[0] + pos
            let right = (channels > 1 ? input[1] : input[0]) + pos
            let written = mp3.withUnsafeMutableBufferPointer { out in
                lame_encode_buffer_ieee_float(lame, left, right, Int32(count), out.base, Int32(capacity))
            }
            guard written >= 0 else { throw SoniqueIOError.writeFailed("LAME error \(written)") }
            if written > 0 { try handle.write(contentsOf: Data(mp3.prefix(Int(written)))) }
            pos += count
        }
    }

    func finish() throws {
        if mp3.count < 7200 { mp3 = [UInt8](repeating: 0, count: 7200) }
        let flushed = mp3.withUnsafeMutableBufferPointer { lame_encode_flush(lame, $0.base, Int32($0.count)) }
        if flushed > 0 { try handle.write(contentsOf: Data(mp3.prefix(Int(flushed)))) }
        // Replace the placeholder Xing frame with the final LAME info tag.
        var tag = [UInt8](repeating: 0, count: 2880)
        let n = tag.withUnsafeMutableBufferPointer { lame_get_lametag_frame(lame, $0.base, $0.count) }
        if n > 0, n <= tag.count {
            try handle.seek(toOffset: UInt64(tagSize))
            try handle.write(contentsOf: Data(tag.prefix(n)))
        }
        try handle.close()
    }

    func abort() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }
}
