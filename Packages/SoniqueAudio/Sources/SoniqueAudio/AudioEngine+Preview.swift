import Foundation
import SoniqueDSP

/// Effect preview playback, analysis readouts and latency measurement.
extension AudioEngine {
    /// Plays planar buffers through the output (effect preview), independent of the
    /// transport. Buffers at another rate are resampled first. Replaces any running preview.
    public func previewPlay(buffers: [[Float]], sampleRate: Double) {
        startPreview(buffers: buffers, sampleRate: sampleRate, alignsCapture: false)
    }

    /// Stops the effect preview.
    public func stopPreview() {
        guard isPreviewing else { return }
        core.previews.publish(nil, view: nil)
        isPreviewing = false
        updateIdle()
    }

    func startPreview(buffers: [[Float]], sampleRate: Double, alignsCapture: Bool) {
        previewID += 1
        let source = PreviewSource(id: previewID, buffers: buffers, sampleRate: sampleRate, outputRate: core.sampleRate, alignsCapture: alignsCapture)
        core.previews.publish(source, view: Unmanaged.passUnretained(source).toOpaque())
        isPreviewing = true
        startPolling()
        updateIdle()
    }

    /// EBU R128 loudness, true peak and phase correlation of the output (analysis panels).
    public var loudness: LoudnessReadout { analyzer.readout }

    /// Recent (left, right) output samples for a vectorscope / goniometer.
    public func vectorscope() -> [SIMD2<Float>] { analyzer.vectorscope() }
    /// The last few thousand frames of the output, left and right (the live spectrum reads this).
    public func outputWindow() -> [[Float]] { analyzer.outputWindow() }

    /// Restarts integrated loudness / true peak measurement.
    public func resetLoudness() { analyzer.reset() }

    /// Measures round-trip latency: plays a chirp burst and records it back through a
    /// loopback (cable from output to input, or speakers into the microphone), then
    /// cross-correlates. Stores the result for the current device pair and returns it in ms.
    public func measureLatency() async throws -> Double {
        guard session == nil, !measuring else { throw RecordingError.alreadyRecording }
        if MicrophonePermission.status == .notDetermined { await requestMicrophoneAccess() }
        guard MicrophonePermission.status == .authorized else { throw RecordingError.microphoneDenied }
        guard resolvedDevice(.output) != nil else { throw RecordingError.noOutputDevice }
        measuring = true
        defer {
            measuring = false
            updateIdle()
        }
        let unit = try openInput()
        let ring = unit.core.captureRing
        ring.drain()
        while unit.core.dropouts.pop() != nil {}
        ensureOutput()
        guard output?.isRunning == true else { throw RecordingError.noOutputDevice }

        let sr = core.sampleRate
        let signal = LatencyMeasurement.testSignal(sampleRate: sr)
        capture.arm()
        startPreview(buffers: [signal, signal], sampleRate: sr, alignsCapture: true)
        let listen = Double(signal.count) / sr + 0.8
        do {
            try await Task.sleep(for: .seconds(listen))
        } catch {
            // Cancelled: stop the test sounds and the capture at once.
            capture.disarm()
            stopPreview()
            throw error
        }
        capture.disarm()
        stopPreview()

        let channels = unit.core.channelCount
        let frames = ring.availableToRead / channels
        guard frames > 0 else { throw RecordingError.measurementFailed("No input was captured.") }
        var interleaved = [Float](repeating: 0, count: frames * channels)
        interleaved.withMutableBase { _ = ring.read(into: $0, count: frames * channels) }
        // Use the loudest input channel.
        var best = [Float](), bestLevel: Float = -1
        for c in 0..<channels {
            let data = (0..<frames).map { interleaved[$0 * channels + c] }
            let level = data.withBase { VectorOps.peak($0, frames) }
            if level > bestLevel {
                bestLevel = level
                best = data
            }
        }
        if abs(unit.sampleRate - sr) > 1e-6 { best = SincResampler.resample(best, ratio: sr / unit.sampleRate) }
        guard bestLevel > 1e-4 else { throw RecordingError.measurementFailed("The test signal wasn't heard. Connect the output to the input or turn the volume up.") }
        guard let estimate = LatencyMeasurement.estimate(reference: signal, recorded: best, sampleRate: sr, maxLag: Int(sr)),
              estimate.confidence >= 2.5 else {
            throw RecordingError.measurementFailed("No clear echo was found. Reduce background noise and try again.")
        }
        let key = EngineSettings.roundTripKey(output: currentOutputDevice?.uid, input: currentInputDevice?.uid)
        settings.measuredRoundTripMs[key] = estimate.milliseconds
        return estimate.milliseconds
    }
}
