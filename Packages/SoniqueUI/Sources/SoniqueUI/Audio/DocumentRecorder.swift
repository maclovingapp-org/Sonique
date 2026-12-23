import Foundation
import SoniqueAudio
import SoniqueCore

/// What a document records through. The app uses the audio engine; headless tests use
/// `SimulatedRecorder`, which writes generated audio and never opens an input device.
@MainActor
public protocol DocumentRecorder: AnyObject {
    var isRecording: Bool { get }
    /// Why recording is impossible right now (no input, access off), or nil.
    var unavailableReason: String? { get }
    /// Seconds recorded so far in the current take.
    var recordedDuration: Double { get }
    /// Count-in beats still to go, or nil.
    var countdown: Int? { get }
    func start(_ options: RecordingOptions) async throws
    /// Stops and returns the take (empty when nothing was recording).
    func stop() -> RecordingResult
    func liveRecording() -> LiveRecording?
}

/// The real recorder: the document's audio engine.
@MainActor
final class EngineRecorder: DocumentRecorder {
    unowned let engine: AudioEngine
    init(engine: AudioEngine) { self.engine = engine }
    var isRecording: Bool { engine.isRecording }
    var unavailableReason: String? { engine.recordingUnavailableReason }
    var recordedDuration: Double { engine.recordedDuration }
    var countdown: Int? { engine.countdown }
    func start(_ options: RecordingOptions) async throws {
        if !engine.microphoneAccess.isGranted {
            guard await engine.requestMicrophoneAccess() else { throw RecordingError.microphoneDenied }
        }
        try await engine.startRecording(options)
    }
    func stop() -> RecordingResult { engine.stopRecording() }
    func liveRecording() -> LiveRecording? { engine.liveRecording() }
}

/// Test recorder: "records" a sine at 220 Hz for as long as it runs (or for `fixedDuration`),
/// written into the project's block store. Never touches the microphone.
@MainActor
public final class SimulatedRecorder: DocumentRecorder {
    public var fixedDuration: Double?
    public var unavailableReason: String?
    public private(set) var isRecording = false
    public var countdown: Int? { nil }
    private var started: Date?
    private var options: RecordingOptions?
    private let blocks: BlockStore
    private let projectProvider: () -> Project

    public init(blocks: BlockStore, project: @escaping () -> Project, duration: Double? = 2) {
        self.blocks = blocks
        projectProvider = project
        fixedDuration = duration
    }

    public var recordedDuration: Double {
        guard isRecording, let started else { return 0 }
        return fixedDuration ?? Date().timeIntervalSince(started)
    }

    public func start(_ options: RecordingOptions) async throws {
        if let unavailableReason { throw RecordingError.deviceFailure(unavailableReason) }
        self.options = options
        started = Date()
        isRecording = true
    }

    public func stop() -> RecordingResult {
        let project = projectProvider()
        let rate = project.sampleRate
        let seconds = max(recordedDuration, 0.1)
        isRecording = false
        guard let o = options else { return RecordingResult(startTime: 0, duration: 0) }
        options = nil
        let n = Int(seconds * rate)
        let sine = (0..<n).map { Float(0.2 * sin(2 * .pi * 220 * Double($0) / rate)) }
        guard let seq = try? blocks.writeSequence(sine) else { return RecordingResult(startTime: 0, duration: 0) }
        let start: Double
        switch o.placement {
        case let .at(t), let .newTracks(t): start = t
        case .appendToTracks: start = o.tracks.compactMap { project.track(id: $0)?.endTime }.max() ?? 0
        }
        var clips: [RecordingResult.RecordedClip] = []
        var newTracks: [Track] = []
        if case .newTracks = o.placement {
            for nt in o.newTracks {
                var t = Track.audio(name: nt.name, channels: 1)
                t.clips = [Clip(name: nt.name, start: start, sampleRate: rate, channels: [seq])]
                newTracks.append(t)
            }
        } else {
            for id in o.tracks {
                let channels = project.track(id: id)?.channelCount ?? 1
                clips.append(.init(trackID: id, clip: Clip(name: project.track(id: id)?.name ?? "Recording", start: start, sampleRate: rate, channels: Array(repeating: seq, count: max(channels, 1)))))
            }
        }
        return RecordingResult(clips: clips, newTracks: newTracks, startTime: start, duration: Double(n) / rate)
    }

    public func liveRecording() -> LiveRecording? { nil }
}

/// What a document plays through. The app uses the audio engine; headless tests use `SimulatedTransport`,
/// whose time they move by hand (no audio device needed).
@MainActor
public protocol DocumentTransport: AnyObject {
    var state: AudioEngine.TransportState { get }
    /// The live playhead while playing.
    var time: Double { get }
    func play(from time: Double)
    func play(_ range: TimeRange)
    func play(from time: Double, looping range: TimeRange)
    func seek(to time: Double)
    func stop()
}

/// The real transport: the document's audio engine.
@MainActor
final class EngineTransport: DocumentTransport {
    unowned let engine: AudioEngine
    init(engine: AudioEngine) { self.engine = engine }
    var state: AudioEngine.TransportState { engine.transportState }
    var time: Double { engine.playheadTime }
    func play(from time: Double) { engine.play(from: time) }
    func play(_ range: TimeRange) { engine.play(range) }
    func play(from time: Double, looping range: TimeRange) { engine.play(from: time, looping: range) }
    func seek(to time: Double) { engine.seek(to: time) }
    func stop() { engine.stop() }
}

/// Test transport: playing moves nothing until the test calls `advance(by:)`; `finish()` ends playback the way
/// the engine does at the end of the project or the range.
@MainActor
public final class SimulatedTransport: DocumentTransport {
    public private(set) var state = AudioEngine.TransportState.stopped
    public private(set) var time: Double = 0
    /// The last thing played: (start, end or nil, looping range or nil).
    public private(set) var lastPlay: (start: Double, end: Double?, loop: TimeRange?)?
    private var end: Double?
    private var loop: TimeRange?
    public var onEnded: (() -> Void)?

    public init() {}

    public func play(from time: Double) { start(time, end: nil, loop: nil) }
    public func play(_ range: TimeRange) { start(range.start, end: range.end, loop: nil) }
    public func play(from time: Double, looping range: TimeRange) { start(time, end: range.end, loop: range) }
    public func seek(to t: Double) { time = max(0, t) }
    public func stop() { state = .stopped }

    private func start(_ t: Double, end e: Double?, loop l: TimeRange?) {
        time = t
        end = e
        loop = l
        state = .playing
        lastPlay = (t, e, l)
    }

    /// Moves the playhead as if `seconds` had played (wrapping inside a loop).
    public func advance(by seconds: Double) {
        guard state == .playing else { return }
        time += seconds
        if let l = loop, time >= l.end { time = l.start + (time - l.end).truncatingRemainder(dividingBy: max(l.duration, 0.001)) }
    }

    /// Ends playback as the engine does when it reaches the end.
    public func finish(at endTime: Double) {
        time = endTime
        state = .stopped
        onEnded?()
    }
}
