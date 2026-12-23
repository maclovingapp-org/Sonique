import Foundation
import os
import SoniqueDSP

/// Renders a clip's non-destructive processing (spectral mask → speed & rate conversion →
/// time-stretch & pitch) into a project-rate `ClipRenderCache` covering the full source.
/// Streaming: memory use is independent of clip length.
public enum ClipRenderer {
    static let chunk = 65_536
    static let signposter = OSSignposter(subsystem: "com.macloving.sonique", category: "ClipRender")

    /// Output frames the render produces for `clip` at `projectRate`.
    public static func expectedFrames(_ clip: Clip, projectRate: Double) -> Int64 {
        Int64((Double(clip.sourceLength) * projectRate / (clip.sampleRate * clip.speed) * clip.stretch).rounded())
    }

    public static func render(_ clip: Clip, projectRate: Double, store: BlockStore, progress: (Double) -> Void = { _ in }) throws -> ClipRenderCache {
        let state = signposter.beginInterval("Render clip")
        defer { signposter.endInterval("Render clip", state) }
        let channels = clip.channelCount
        let length = clip.sourceLength
        let readers = clip.channels.map { SequenceReader(store: store, sequence: $0) }
        let writers = (0..<channels).map { _ in SequenceWriter(store: store) }
        let expected = expectedFrames(clip, projectRate: projectRate)
        var written: Int64 = 0

        // Stage 1: spectral mask at the source rate.
        var mask: SpectralMaskProcessor?
        if !clip.spectralMask.isEmpty {
            let spf = clip.timelineSecondsPerSample
            let regions = clip.spectralMask.map {
                SpectralRegion(startFrame: Int64($0.startTime / spf), endFrame: Int64($0.endTime / spf), lowHz: $0.lowHz, highHz: $0.highHz, gainDB: $0.gainDB, feather: $0.feather)
            }
            let m = SpectralMaskProcessor(regions: regions)
            try m.prepare(format: AudioFormatInfo(sampleRate: clip.sampleRate, channelCount: channels, totalFrames: length), context: EffectContext())
            mask = m
        }
        // Stage 2: rate/speed conversion.
        let ratio = projectRate / (clip.sampleRate * clip.speed)
        let resamplers: [SincResampler]? = abs(ratio - 1) > 1e-9 ? (0..<channels).map { _ in SincResampler(ratio: ratio, quality: .high) } : nil
        // Stage 3: stretch / pitch.
        let pitch = pow(2, clip.pitchCents / 1200)
        var stretcher: TimeStretcher?
        if clip.stretch != 1 || clip.pitchCents != 0 {
            let s = TimeStretcher(channelCount: channels, sampleRate: projectRate, mode: .music)
            s.timeRatio = clip.stretch
            s.pitchRatio = pitch
            stretcher = s
        }

        func emit(_ data: [[Float]]) throws {
            guard let n = data.first?.count, n > 0 else { return }
            let keep = Int(max(0, min(Int64(n), expected - written)))
            guard keep > 0 else { return }
            for c in 0..<channels { try writers[c].append(Array(data[c].prefix(keep))) }
            written += Int64(keep)
        }

        func stage3(_ data: [[Float]], final: Bool) throws {
            guard let s = stretcher else { try emit(data); return }
            var out = AudioOutput(channelCount: channels)
            if let n = data.first?.count, n > 0 {
                withExtendedLifetime(data) {
                    let ptrs = data.map { d in d.withUnsafeBufferPointer { $0 } }
                    s.process(AudioChunk(channels: ptrs, frameCount: n, startFrame: 0), into: &out)
                }
            }
            if final { s.finish(into: &out) }
            try emit(out.channels)
        }

        func stage2(_ data: [[Float]], final: Bool) throws {
            guard let rs = resamplers else { try stage3(data, final: final); return }
            var outs = [[Float]](repeating: [], count: channels)
            for c in 0..<channels {
                data[c].withUnsafeBufferPointer { rs[c].process($0, output: &outs[c]) }
                if final { rs[c].flush(output: &outs[c]) }
            }
            let n = outs.map(\.count).min() ?? 0
            try stage3(outs.map { Array($0.prefix(n)) }, final: final)
        }

        var pos: Int64 = 0
        var buffers = [[Float]](repeating: [Float](repeating: 0, count: chunk), count: channels)
        while pos < length {
            try Task.checkCancellation()
            let n = Int(min(Int64(chunk), length - pos))
            for c in 0..<channels {
                try buffers[c].withMutableBase { try readers[c].read(from: pos, count: n, into: $0) }
            }
            var data = buffers.map { Array($0.prefix(n)) }
            if let m = mask {
                var out = AudioOutput(channelCount: channels)
                try withExtendedLifetime(data) {
                    let ptrs = data.map { d in d.withUnsafeBufferPointer { $0 } }
                    try m.process(AudioChunk(channels: ptrs, frameCount: n, startFrame: pos), into: &out)
                }
                data = out.channels
            }
            pos += Int64(n)
            let final = pos >= length && mask == nil
            try stage2(data, final: final)
            progress(Double(pos) / Double(max(length, 1)))
        }
        if let m = mask {
            var out = AudioOutput(channelCount: channels)
            try m.finish(into: &out)
            try stage2(out.channels, final: true)
        } else if length == 0 {
            try stage2([[Float]](repeating: [], count: channels), final: true)
        }
        // Pad any shortfall so the cache length is exact.
        if written < expected {
            let pad = [Float](repeating: 0, count: Int(expected - written))
            for c in 0..<channels { try writers[c].append(pad) }
        }
        return ClipRenderCache(key: clip.renderKey(projectRate: projectRate), channels: try writers.map { try $0.finish() }, sampleRate: projectRate)
    }
}
