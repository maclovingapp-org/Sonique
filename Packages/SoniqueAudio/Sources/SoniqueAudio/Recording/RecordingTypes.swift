import Foundation
import SoniqueCore

/// How and where to record.
public struct RecordingOptions: Sendable, Hashable {
    /// Where the new audio goes on the timeline.
    public enum Placement: Sendable, Hashable {
        /// Into `tracks`, starting at a timeline time ("record from anywhere").
        case at(Double)
        /// Into `tracks`, after the end of their last clip (the latest end among them).
        case appendToTracks
        /// Into newly created tracks (`newTracks`), starting at a time (Record New Track).
        case newTracks(at: Double)
    }

    /// A track to create for `.newTracks`.
    public struct NewTrack: Sendable, Hashable {
        public var name: String
        /// Device input channels (0-based) feeding the new track's channels.
        public var inputChannels: [Int]
        public init(name: String = "Recording", inputChannels: [Int] = [0]) {
            self.name = name
            self.inputChannels = inputChannels.isEmpty ? [0] : inputChannels
        }
    }

    /// Punch and roll: play `preRoll` seconds before the punch point, then replace the
    /// track's audio from the punch point onward, crossfading over `crossfade` seconds.
    public struct PunchAndRoll: Sendable, Hashable {
        public var punchTime: Double
        public var preRoll: Double
        public var crossfade: Double
        public init(punchTime: Double, preRoll: Double = 3, crossfade: Double = 0.01) {
            self.punchTime = max(punchTime, 0)
            self.preRoll = max(preRoll, 0)
            self.crossfade = max(crossfade, 0)
        }
    }

    /// Sound-activated recording: audio is kept only while the input is above the threshold
    /// (with hysteresis and a hold time); silence in between is skipped.
    public struct SoundActivation: Sendable, Hashable {
        public var thresholdDB: Double
        /// The gate closes only below `thresholdDB − hysteresisDB`.
        public var hysteresisDB: Double
        /// Seconds the gate stays open after the level falls below the close threshold.
        public var holdSeconds: Double
        public init(thresholdDB: Double = -40, hysteresisDB: Double = 6, holdSeconds: Double = 1) {
            self.thresholdDB = thresholdDB
            self.hysteresisDB = max(hysteresisDB, 0)
            self.holdSeconds = max(holdSeconds, 0)
        }
    }

    /// Armed/selected tracks to record into (ignored for `.newTracks`).
    public var tracks: [TrackID]
    public var placement: Placement
    public var newTracks: [NewTrack]
    public var punch: PunchAndRoll?
    /// Seconds of playback before the record point (lead-in).
    public var leadIn: Double
    /// Metronome count-in beats before recording (3-2-1 countdown events), 0 = none.
    public var countInBeats: Int
    public var soundActivation: SoundActivation?
    /// Stop automatically after this many seconds of recording.
    public var duration: Double?
    /// Clip name; defaults to the track name.
    public var clipName: String?
    /// Hear other tracks while recording; nil uses `EngineSettings.overdub`.
    public var overdub: Bool?

    public init(tracks: [TrackID] = [], placement: Placement = .appendToTracks, newTracks: [NewTrack] = [NewTrack()], punch: PunchAndRoll? = nil, leadIn: Double = 0, countInBeats: Int = 0, soundActivation: SoundActivation? = nil, duration: Double? = nil, clipName: String? = nil, overdub: Bool? = nil) {
        self.tracks = tracks
        self.placement = placement
        self.newTracks = newTracks
        self.punch = punch
        self.leadIn = max(leadIn, 0)
        self.countInBeats = min(max(countInBeats, 0), 16)
        self.soundActivation = soundActivation
        self.duration = duration
        self.clipName = clipName
        self.overdub = overdub
    }
}

/// What a finished recording produced. Apply it to the project with `apply(to:)`.
public struct RecordingResult: Sendable {
    public struct RecordedClip: Sendable {
        public var trackID: TrackID
        public var clip: Clip
        public init(trackID: TrackID, clip: Clip) {
            self.trackID = trackID
            self.clip = clip
        }
    }

    /// Clips for existing tracks.
    public var clips: [RecordedClip]
    /// Newly created tracks (already containing their clip), for `.newTracks`.
    public var newTracks: [Track]
    /// Timeline ranges where input was lost (overruns, device discontinuities, device loss).
    public var dropouts: [TimeRange]
    /// Timeline time of the first recorded (visible) sample.
    public var startTime: Double
    public var duration: Double
    public var punch: RecordingOptions.PunchAndRoll?
    /// Seconds the audio was shifted earlier to compensate round-trip latency.
    public var latencyCompensation: Double
    /// Crash-recovery journal for this take (delete once the project is saved).
    public var recoveryJournal: URL?

    public init(clips: [RecordedClip] = [], newTracks: [Track] = [], dropouts: [TimeRange] = [], startTime: Double, duration: Double, punch: RecordingOptions.PunchAndRoll? = nil, latencyCompensation: Double = 0, recoveryJournal: URL? = nil) {
        self.clips = clips
        self.newTracks = newTracks
        self.dropouts = dropouts
        self.startTime = startTime
        self.duration = duration
        self.punch = punch
        self.latencyCompensation = latencyCompensation
        self.recoveryJournal = recoveryJournal
    }

    public var isEmpty: Bool { clips.isEmpty && newTracks.isEmpty }

    /// Labels for a "Recording dropouts" label track.
    public var dropoutLabels: [Label] {
        dropouts.map { Label(start: $0.start, end: $0.end, text: "Dropout") }
    }

    /// Inserts the recording into `project`: appends clips (punch-and-roll first removes the
    /// track's audio after the punch point so the new clip crossfades in), adds new tracks,
    /// and adds a "Recording dropouts" label track when input was lost.
    public func apply(to project: inout Project) {
        for rc in clips {
            guard let ti = project.trackIndex(id: rc.trackID) else { continue }
            if let punch {
                project.tracks[ti].clips = RecordingResult.truncating(project.tracks[ti].clips, at: punch.punchTime)
            }
            project.tracks[ti].clips.append(rc.clip)
        }
        project.tracks.append(contentsOf: newTracks)
        if !dropouts.isEmpty {
            var labels = Track.labels(name: "Recording dropouts")
            labels.labels = dropoutLabels
            project.tracks.append(labels)
        }
    }

    /// Clips with everything at or after `time` removed (non-destructively trimmed).
    static func truncating(_ clips: [Clip], at time: Double) -> [Clip] {
        clips.compactMap { clip in
            if clip.start >= time { return nil }
            guard clip.end > time else { return clip }
            var c = clip
            let cut = Int64(((clip.end - time) / clip.timelineSecondsPerSample).rounded())
            c.trimEnd += min(cut, c.visibleSourceLength)
            return c
        }
    }
}

/// Live view of a recording in progress (for drawing its waveform).
public struct LiveRecording: Sendable {
    public struct Take: Sendable {
        public var trackID: TrackID
        /// Blocks already committed to disk, one sequence per channel.
        public var sequences: [SampleSequence]
        /// Samples not yet committed, one array per channel.
        public var pendingTail: [[Float]]
        public var totalFrames: Int64 { (sequences.first?.length ?? 0) + Int64(pendingTail.first?.count ?? 0) }
    }

    /// Timeline time of the first captured sample (before trimming the pre-roll).
    public var sourceStart: Double
    /// Timeline time where the visible recording starts.
    public var recordStart: Double
    public var sampleRate: Double
    public var takes: [Take]
    public var dropouts: [TimeRange]
}

/// Errors starting or running a recording.
public enum RecordingError: Error, LocalizedError, Equatable {
    case noInputDevice
    case microphoneDenied
    case noOutputDevice
    case alreadyRecording
    case noTracks
    case deviceFailure(String)
    case measurementFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noInputDevice: "No audio input device is connected. Connect a microphone or audio interface to record."
        case .microphoneDenied: "Sonique doesn't have permission to use the microphone. Allow it in System Settings ▸ Privacy & Security ▸ Microphone."
        case .noOutputDevice: "No audio output device is available."
        case .alreadyRecording: "A recording is already in progress."
        case .noTracks: "Choose at least one track to record into."
        case let .deviceFailure(message): "The audio device reported an error: \(message)"
        case let .measurementFailed(message): "Latency measurement failed: \(message)"
        }
    }
}

/// Round-trip latency compensation arithmetic.
public enum LatencyCompensation {
    /// Seconds recorded audio is moved earlier: the measured round trip when available,
    /// otherwise the reported hardware latencies of both devices, plus the user's per-device
    /// offset and the plugin latency the performer heard.
    public static func shift(outputHardware: Double, inputHardware: Double, measuredRoundTrip: Double?, userOffsetMs: Double, pluginLatencyFrames: Int, sampleRate: Double) -> Double {
        let base = measuredRoundTrip ?? (outputHardware + inputHardware)
        return base + userOffsetMs / 1_000 + Double(pluginLatencyFrames) / sampleRate
    }

    /// Timeline time of the first captured sample.
    public static func sourceStart(transportStart: Double, shift: Double) -> Double { transportStart - shift }

    /// Source frames hidden before the visible record start.
    public static func trimFrames(recordStart: Double, sourceStart: Double, sampleRate: Double) -> Int64 {
        max(0, Int64(((recordStart - sourceStart) * sampleRate).rounded()))
    }
}
