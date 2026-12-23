import Foundation
import SoniqueCore
import Testing
@testable import SoniqueIO

#if DEBUG
private let isReleaseBuild = false
#else
private let isReleaseBuild = true
#endif

@Suite(.enabled(if: isReleaseBuild, "performance budgets are measured in release builds only"))
struct PerformanceTests {
    /// §9: a 10-minute 48 kHz stereo WAV imports in under a second, with progressive blocks well within 1 s.
    @Test func tenMinuteStereoWAVImportsInUnderOneSecond() async throws {
        let dir = try Fixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "ten-minutes.wav")
        let rate = 48_000.0
        let frames = Int(rate) * 600
        var s = ExportSettings(format: .wav, sampleRate: rate, channelCount: 2)
        s.pcmFormat = .int16
        s.dither = .triangle
        let writer = try AudioFileWriter(url: url, settings: s, inputSampleRate: rate, inputChannelCount: 2, metadata: ProjectMetadata(), chapters: [])
        let chunk = 480_000
        let left = Fixture.noise(count: chunk, seed: 7, amplitude: 0.5)
        let right = Fixture.noise(count: chunk, seed: 8, amplitude: 0.5)
        for _ in 0..<(frames / chunk) {
            try left.withUnsafeBufferPointer { l in try right.withUnsafeBufferPointer { r in try writer.write([l, r], frameCount: chunk) } }
        }
        try writer.finish()

        let store = try BlockStore.temporary()
        defer { try? FileManager.default.removeItem(at: store.workingDirectory) }
        let log = ProgressLog()
        let clock = ContinuousClock()
        let start = clock.now
        let firstBlock = FirstEventTime()
        let audio = try await AudioImport.importAudio(from: url, store: store, targetSampleRate: nil) { p in
            log.add(p)
            if !(p.partialChannels.first?.blocks.isEmpty ?? true) { firstBlock.mark(clock.now) }
        }
        let elapsed = clock.now - start
        print("Import of 10 min 48 kHz stereo WAV: \(elapsed); first block after \(firstBlock.time.map { $0 - start } ?? .zero)")
        #expect(audio.frameCount == Int64(frames))
        #expect(elapsed < .seconds(1), "import took \(elapsed)")
        if let first = firstBlock.time { #expect(first - start < .seconds(1)) }
    }
}

final class FirstEventTime: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: ContinuousClock.Instant?
    func mark(_ t: ContinuousClock.Instant) { lock.withLock { if stored == nil { stored = t } } }
    var time: ContinuousClock.Instant? { lock.withLock { stored } }
}
