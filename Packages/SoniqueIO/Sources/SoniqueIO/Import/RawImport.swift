import Foundation
import SoniqueCore

/// Raw (headerless) data import and Audacity-style format guessing.
enum RawImporter {
    static func importRaw(_ url: URL, settings s: RawImportSettings, store: BlockStore, cancel: CancellationFlag) throws -> ImportedAudio {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let fileSize = Int((try? handle.seekToEnd()) ?? 0)
        let available = max(0, fileSize - s.startOffset)
        let bytesPerFrame = s.encoding.bytesPerSample * Double(s.channelCount)
        let totalFrames = Int((Double(available) * s.amountPercent / 100 / bytesPerFrame).rounded(.down))
        let sink = try ImportSink(store: store, channels: s.channelCount, sourceRate: s.sampleRate, targetRate: nil,
                                  expectedFrames: Int64(totalFrames), cancel: cancel)
        try handle.seek(toOffset: UInt64(s.startOffset))
        // VOX packs two samples per byte: keep chunks on whole bytes.
        let chunkFrames = s.encoding == .voxADPCM ? 131_072 : 65_536
        var planar = [[Float]](repeating: [], count: s.channelCount)
        var vox = [RawCodecs.VoxState](repeating: RawCodecs.VoxState(), count: s.channelCount)
        var done = 0
        while done < totalFrames {
            try cancel.check()
            let frames = min(chunkFrames, totalFrames - done)
            let byteCount = Int((Double(frames) * bytesPerFrame).rounded(.up))
            guard let data = try handle.read(upToCount: byteCount), data.count >= byteCount else { break }
            data.withUnsafeBytes { RawCodecs.decode($0, settings: s, frames: frames, into: &planar, vox: &vox) }
            try sink.append(planar, frames: frames)
            done += frames
        }
        let channels = try sink.finish()
        let info = AudioFileInfo(url: url, formatName: "Raw", codecName: s.encoding.displayName, sampleRate: s.sampleRate,
                                 channelCount: s.channelCount, frameCount: channels.first?.length ?? 0,
                                 bitDepth: s.encoding == .voxADPCM ? 12 : Int(s.encoding.bytesPerSample * 8),
                                 isLossless: true)
        return ImportedAudio(channels: channels, sampleRate: s.sampleRate, info: info)
    }

    /// Heuristic guess of encoding, byte order and channel count: decodes the start of the file with
    /// every candidate and picks the "smoothest" plausible interpretation (as Audacity's RawAudioGuess does).
    static func guess(_ url: URL) -> RawImportSettings {
        guard let h = try? FileHandle(forReadingFrom: url) else { return RawImportSettings() }
        defer { try? h.close() }
        let sample = (try? h.read(upToCount: 1 << 18)) ?? Data()
        guard sample.count >= 64 else { return RawImportSettings() }
        var best = RawImportSettings()
        var bestScore = Double.infinity
        for encoding in RawImportSettings.Encoding.allCases where encoding != .voxADPCM {
            let orders: [RawImportSettings.ByteOrder] = encoding.bytesPerSample > 1 ? [.little, .big] : [.little]
            for order in orders {
                for channels in 1...2 {
                    let s = RawImportSettings(encoding: encoding, byteOrder: order, channelCount: channels)
                    guard let score = score(sample, s) else { continue }
                    if score < bestScore {
                        bestScore = score
                        best = s
                    }
                }
            }
        }
        return best
    }

    /// Lower is smoother. Nil when the interpretation is implausible (NaN, huge floats, packed 16-bit pairs).
    static func score(_ data: Data, _ s: RawImportSettings) -> Double? {
        let frames = min(Int(Double(data.count) / (s.encoding.bytesPerSample * Double(s.channelCount))), 16_384)
        guard frames > 16 else { return nil }
        var planar = [[Float]](repeating: [], count: s.channelCount)
        var vox = [RawCodecs.VoxState](repeating: RawCodecs.VoxState(), count: s.channelCount)
        data.withUnsafeBytes { RawCodecs.decode($0, settings: s, frames: frames, into: &planar, vox: &vox) }
        var total = 0.0
        for ch in planar {
            guard let r = roughness(ArraySlice(ch.prefix(frames))) else { return nil }
            // Real audio passes near zero regularly; misread words (e.g. float bit patterns read as
            // integers) sit in a narrow band far from zero.
            let slice = ch.prefix(frames)
            let peak = slice.reduce(Float(0)) { max($0, abs($1)) }
            let nearZero = slice.filter { abs($0) < 0.1 * peak }.count
            total += Double(nearZero) < 0.005 * Double(frames) ? r * 4 + 1 : r
        }
        // A 32/24-bit word whose low 16 bits form a smooth signal is really packed 16-bit data.
        if s.encoding == .int32 || s.encoding == .float32 {
            var low = RawImportSettings(encoding: .int16, byteOrder: s.byteOrder, channelCount: s.channelCount * 2)
            low.startOffset = 0
            var lp = [[Float]](repeating: [], count: low.channelCount)
            var lv = [RawCodecs.VoxState](repeating: RawCodecs.VoxState(), count: low.channelCount)
            data.withUnsafeBytes { RawCodecs.decode($0, settings: low, frames: frames, into: &lp, vox: &lv) }
            let halves = lp.compactMap { roughness(ArraySlice($0.prefix(frames))) }
            if halves.count == lp.count, halves.allSatisfy({ $0 < 0.5 }) { return nil }
        }
        let prior: Double = switch s.encoding {
        case .int16: 0
        case .float32, .int24, .float64: 0.05
        case .uLaw, .aLaw: 0.1
        default: 0.15
        }
        return total / Double(planar.count) * (1 + prior) * (s.channelCount == 1 ? 1 : 1.01)
    }

    /// Mean absolute first difference over mean absolute value.
    static func roughness(_ x: ArraySlice<Float>) -> Double? {
        var jump = 0.0, level = 0.0
        var prev = Double(x.first ?? 0)
        for v in x {
            let d = Double(v)
            guard d.isFinite, abs(d) <= 4 else { return nil }
            jump += abs(d - prev)
            level += abs(d)
            prev = d
        }
        guard level > 1e-9 else { return 10 }
        return jump / level
    }
}
