import Accelerate
import AVFoundation
import CoreMedia
import Foundation

/// Extracts the first audio track of movies and other AVFoundation-readable containers
/// (MOV/MP4/M4V) as Float32 with `AVAssetReader`.
enum AssetReaderSource {
    static func decode(_ url: URL, cancel: CancellationFlag,
                       makeSink: (_ channels: Int, _ rate: Double, _ frames: Int64) throws -> ImportSink) async throws -> ImportSink {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw SoniqueIOError.unsupportedFormat("no audio track in \(url.lastPathComponent)")
        }
        let descriptions = try await track.load(.formatDescriptions)
        guard let desc = descriptions.first, let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(desc) else {
            throw SoniqueIOError.corrupt("audio track without a format")
        }
        let native = asbdPointer.pointee
        let channels = Int(native.mChannelsPerFrame)
        let rate = native.mSampleRate
        let timeRange = try await track.load(.timeRange)
        guard channels > 0, rate > 0 else { throw SoniqueIOError.corrupt("audio track without a format") }
        // An indefinite duration is NaN.
        let length = (timeRange.duration.seconds * rate).rounded()
        let expected = length > 0 && length < 1e15 ? Int64(length) : 0
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw SoniqueIOError.unsupportedFormat("audio track cannot be decoded") }
        reader.add(output)
        guard reader.startReading() else {
            throw SoniqueIOError.unreadable(reader.error?.localizedDescription ?? url.lastPathComponent)
        }
        let sink = try makeSink(channels, rate, expected)
        var planar = [[Float]](repeating: [], count: channels)
        var interleaved = [Float]()
        while let buffer = output.copyNextSampleBuffer() {
            try cancel.check()
            if Task.isCancelled {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let byteCount = CMBlockBufferGetDataLength(block)
            let frames = min(CMSampleBufferGetNumSamples(buffer), byteCount / 4 / channels)
            guard frames > 0 else { continue }
            if interleaved.count < byteCount / 4 { interleaved = [Float](repeating: 0, count: byteCount / 4) }
            let status = interleaved.withUnsafeMutableBytes { raw -> OSStatus in
                guard let base = raw.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: byteCount, destination: base)
            }
            try caCheck(status, "Reading audio samples")
            for c in 0..<channels {
                if planar[c].count < frames { planar[c] = [Float](repeating: 0, count: frames) }
                interleaved.withUnsafeBufferPointer { src in
                    planar[c].withUnsafeMutableBufferPointer { dst in
                        vDSP_mmov(src.base + c, dst.base, 1, vDSP_Length(frames), vDSP_Length(channels), 1)
                    }
                }
            }
            try sink.append(planar, frames: frames)
        }
        if reader.status == .failed {
            throw SoniqueIOError.unreadable(reader.error?.localizedDescription ?? url.lastPathComponent)
        }
        return sink
    }
}
