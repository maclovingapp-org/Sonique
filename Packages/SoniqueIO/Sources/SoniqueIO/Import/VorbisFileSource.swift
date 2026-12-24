import CVorbis
import Foundation
import SoniqueCore

/// Vorbis/Opus multichannel order ↔ WAV/SMPTE order (L R C LFE BL BR SL SR).
enum VorbisChannelOrder {
    /// For each WAV-order output channel, the index of the Vorbis-order channel.
    static func vorbisToWAV(_ count: Int) -> [Int] {
        switch count {
        case 3: [0, 2, 1]
        case 5: [0, 2, 1, 3, 4]
        case 6: [0, 2, 1, 5, 3, 4]
        case 7: [0, 2, 1, 6, 5, 3, 4]
        case 8: [0, 2, 1, 7, 5, 6, 3, 4]
        default: Array(0..<count)
        }
    }

    /// For each Vorbis-order channel, the index of the WAV-order channel.
    static func wavToVorbis(_ count: Int) -> [Int] {
        let forward = vorbisToWAV(count)
        var inverse = [Int](repeating: 0, count: count)
        for (wav, vorbis) in forward.enumerated() { inverse[vorbis] = wav }
        return inverse
    }
}

/// Decodes Ogg Vorbis with libvorbisfile.
final class VorbisFileSource {
    private let file: UnsafeMutablePointer<OggVorbis_File>
    let channels: Int
    let sampleRate: Double
    let totalFrames: Int64
    let bitRate: Int?

    init(url: URL) throws {
        let vf = UnsafeMutablePointer<OggVorbis_File>.allocate(capacity: 1)
        file = vf
        let status = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return ov_fopen(path, vf)
        }
        guard status == 0 else {
            file.deallocate()
            throw SoniqueIOError.unreadable("not an Ogg Vorbis stream (\(status))")
        }
        guard let info = ov_info(file, -1) else {
            ov_clear(file)
            file.deallocate()
            throw SoniqueIOError.corrupt("missing Vorbis header")
        }
        channels = Int(info.pointee.channels)
        sampleRate = Double(info.pointee.rate)
        let total = ov_pcm_total(file, -1)
        totalFrames = total > 0 ? total : 0
        let nominal = info.pointee.bitrate_nominal
        let avg = ov_bitrate(file, -1)
        bitRate = avg > 0 ? Int(avg) : (nominal > 0 ? Int(nominal) : nil)
    }

    deinit {
        ov_clear(file)
        file.deallocate()
    }

    /// Vorbis comments as (key, value) pairs.
    var comments: [(String, String)] {
        guard let vc = ov_comment(file, -1), let list = vc.pointee.user_comments, let lengths = vc.pointee.comment_lengths else { return [] }
        var out: [(String, String)] = []
        for i in 0..<Int(vc.pointee.comments) {
            guard let p = list[i] else { continue }
            let data = Data(bytes: p, count: Int(lengths[i]))
            let s = String(decoding: data, as: UTF8.self)
            guard let eq = s.firstIndex(of: "=") else { continue }
            out.append((String(s[s.startIndex..<eq]), String(s[s.index(after: eq)...])))
        }
        return out
    }

    func decode(into sink: ImportSink) throws {
        let order = VorbisChannelOrder.vorbisToWAV(channels)
        var section: Int32 = 0
        var checkedSection: Int32 = -1
        var pcm: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>?
        while true {
            let n = ov_read_float(file, &pcm, 4096, &section)
            if n == 0 { break }
            if n < 0 {
                if n == OV_HOLE { continue }
                throw SoniqueIOError.corrupt("Vorbis decode error \(n)")
            }
            guard let pcm else { continue }
            if section != checkedSection {
                // Chained streams may change format at a link; `pcm` then holds that link's channel count.
                checkedSection = section
                guard let link = ov_info(file, section), Int(link.pointee.channels) == channels else {
                    throw SoniqueIOError.unsupportedFormat("an Ogg file whose channel count changes partway")
                }
            }
            var pointers: [UnsafePointer<Float>] = []
            for c in 0..<channels {
                guard let p = pcm[order[c]] else { throw SoniqueIOError.corrupt("missing Vorbis channel") }
                pointers.append(UnsafePointer(p))
            }
            try sink.append(pointers, frames: Int(n))
        }
    }

    /// File info for probing.
    func info(url: URL) -> AudioFileInfo {
        let (meta, chapters) = VorbisComments.metadata(from: comments)
        return AudioFileInfo(url: url, formatName: "Ogg", codecName: "Vorbis", sampleRate: sampleRate, channelCount: channels,
                             frameCount: totalFrames, bitRate: bitRate, isLossless: false, metadata: meta, chapters: chapters)
    }
}
