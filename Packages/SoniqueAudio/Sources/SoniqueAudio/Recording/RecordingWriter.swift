import Foundation
import os
import SoniqueCore
import SoniqueDSP
import Synchronization

/// Where one take goes.
struct TakeTarget: Sendable {
    var trackID: TrackID
    /// Device input channel feeding each track channel.
    var inputChannels: [Int]
    var clipName: String
    /// Set for Record New Track: the track to create.
    var newTrackName: String?
}

/// The interleaved capture stream of one input device.
struct CaptureSource: @unchecked Sendable {
    let ring: SPSCRingBuffer
    let dropouts: SPSCQueue<DropoutEvent>
    let sampleRate: Double
    let channels: Int

    init(_ core: InputCore) {
        ring = core.captureRing
        dropouts = core.dropouts
        sampleRate = core.sampleRate
        channels = core.channelCount
    }
}

/// Everything the writer needs to turn the capture stream into clips.
struct RecordingPlan: Sendable {
    var targets: [TakeTarget]
    var projectRate: Double
    /// Timeline time the first captured frame was played against (transport start).
    var transportStart: Double
    /// Visible start of the recording (the record point; punch point − crossfade).
    var recordStart: Double
    /// Seconds the audio is moved earlier (round-trip latency compensation).
    var latencyShift: Double
    /// Seconds between block commits (crash safety).
    var flushInterval: Double
    var soundActivation: RecordingOptions.SoundActivation?
    var punch: RecordingOptions.PunchAndRoll?

    var sourceStart: Double { LatencyCompensation.sourceStart(transportStart: transportStart, shift: latencyShift) }
    var trimFrames: Int64 { LatencyCompensation.trimFrames(recordStart: recordStart, sourceStart: sourceStart, sampleRate: projectRate) }
}

/// Drains the capture ring on a high-priority thread into one `SequenceWriter` per track
/// channel: inserts silence for dropouts (keeping sync), converts the device rate to the
/// project rate, applies sound activation, and commits blocks every `flushInterval` seconds
/// so a crash loses at most that much audio (a JSON journal lists the committed blocks).
final class RecordingWriter: @unchecked Sendable {
    let plan: RecordingPlan
    private var source: CaptureSource
    private let pendingSource = Mutex<(source: CaptureSource, gap: Double)?>(nil)
    private let store: BlockStore
    private let stopRequested = AtomicFlag()
    private let finished = DispatchSemaphore(value: 0)
    private let wake = DispatchSemaphore(value: 0)
    private let journalURL: URL
    private static let log = Logger(subsystem: "com.macloving.sonique", category: "Recording")

    // Writer-thread state.
    private var writers: [[SequenceWriter]] = []
    private var resamplers: [Int: SincResampler] = [:]
    private var gate: SoundActivationGate?
    private var streamPosition: Int64 = 0
    /// Seconds of capture stream consumed from earlier sources (device fallback).
    private var timeBase: Double = 0
    private var projectFramesSeen: Int64 = 0
    private var projectFramesExpected: Double = 0
    private var framesSinceFlush: Int64 = 0

    private struct Live {
        var sequences: [[SampleSequence]]
        var tails: [[[Float]]]
        var dropouts: [TimeRange] = []
        /// The first error writing audio or its journal (disk full, disk removed, …).
        var failure: String?
    }

    private let live: Mutex<Live>
    /// Frames (project rate) appended per track so far.
    let framesRecorded = Atomic<Int64>(0)

    init(plan: RecordingPlan, source: CaptureSource, store: BlockStore) {
        self.plan = plan
        self.source = source
        self.store = store
        journalURL = store.workingDirectory.appending(path: "Recovery/Recording-\(UUID().uuidString).json")
        writers = plan.targets.map { t in t.inputChannels.map { _ in SequenceWriter(store: store) } }
        live = Mutex(Live(
            sequences: plan.targets.map { t in t.inputChannels.map { _ in SampleSequence() } },
            tails: plan.targets.map { t in t.inputChannels.map { _ in [] } }))
        if let sa = plan.soundActivation { gate = SoundActivationGate(sa, sampleRate: plan.projectRate) }
        makeResamplers()
    }

    private func makeResamplers() {
        resamplers.removeAll()
        guard abs(source.sampleRate - plan.projectRate) > 1e-6 else { return }
        for c in Set(plan.targets.flatMap(\.inputChannels)) {
            resamplers[c] = SincResampler(ratio: plan.projectRate / source.sampleRate, quality: .high)
        }
    }

    /// Continues the take on another input device (the previous one disappeared).
    /// `gap` seconds of silence are inserted and reported as a dropout.
    func switchSource(_ newSource: CaptureSource, gap: Double) {
        pendingSource.withLock { $0 = (newSource, max(gap, 0)) }
        wake.signal()
    }

    // MARK: Control (main thread)

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "Sonique Recording Writer"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Stops after draining everything captured so far and returns the clips.
    func finish() -> RecordingResult {
        stopRequested.store(true)
        wake.signal()
        finished.wait()
        return makeResult()
    }

    /// Dropouts so far (cheap; no sample copies).
    func dropoutRanges() -> [TimeRange] { live.withLock { $0.dropouts } }

    func liveRecording() -> LiveRecording {
        live.withLock { l in
            LiveRecording(
                sourceStart: plan.sourceStart, recordStart: plan.recordStart, sampleRate: plan.projectRate,
                takes: plan.targets.indices.map { LiveRecording.Take(trackID: plan.targets[$0].trackID, sequences: l.sequences[$0], pendingTail: l.tails[$0]) },
                dropouts: l.dropouts)
        }
    }

    // MARK: Writer thread

    private func run() {
        let chunk = 8_192
        var interleaved = [Float](repeating: 0, count: chunk * 32)
        while true {
            let ch = max(source.channels, 1)
            if let ev = source.dropouts.peek(), ev.streamFrame <= streamPosition {
                _ = source.dropouts.pop()
                insertSilence(frames: ev.missing, interleaved: &interleaved, chunk: chunk)
                continue
            }
            var available = source.ring.availableToRead / ch
            if let ev = source.dropouts.peek() { available = min(available, Int(ev.streamFrame - streamPosition)) }
            if available > 0 {
                let k = min(available, chunk)
                interleaved.withMutableBase { _ = source.ring.read(into: $0, count: k * ch) }
                process(interleaved, frames: k)
                streamPosition += Int64(k)
                continue
            }
            if let next = pendingSource.withLock({ p -> (source: CaptureSource, gap: Double)? in
                let v = p
                p = nil
                return v
            }) {
                switchTo(next.source, gap: next.gap, interleaved: &interleaved, chunk: chunk)
                continue
            }
            if stopRequested.load() && source.ring.availableToRead < ch { break }
            _ = wake.wait(timeout: .now() + .milliseconds(10))
        }
        flushResamplers()
        commit()
        finished.signal()
    }

    private func switchTo(_ next: CaptureSource, gap: Double, interleaved: inout [Float], chunk: Int) {
        let gapFrames = Int64((gap * source.sampleRate).rounded())
        if gapFrames > 0 { insertSilence(frames: gapFrames, interleaved: &interleaved, chunk: chunk) }
        flushResamplers()
        timeBase += Double(streamPosition) / source.sampleRate
        streamPosition = 0
        source = next
        makeResamplers()
    }

    private func insertSilence(frames: Int64, interleaved: inout [Float], chunk: Int) {
        let start = plan.sourceStart + timeBase + Double(streamPosition) / source.sampleRate
        live.withLock { $0.dropouts.append(TimeRange(start, start + Double(frames) / source.sampleRate)) }
        RecordingWriter.log.warning("Recording dropout: \(frames) frames at \(start, privacy: .public) s")
        var remaining = frames
        for i in interleaved.indices { interleaved[i] = 0 }
        while remaining > 0 {
            let k = Int(min(remaining, Int64(chunk)))
            process(interleaved, frames: k)
            remaining -= Int64(k)
            streamPosition += Int64(k)
        }
    }

    /// Splits interleaved device frames per used input channel, resamples, gates, appends.
    private func process(_ interleaved: [Float], frames k: Int) {
        let ch = max(source.channels, 1)
        projectFramesExpected += Double(k) * plan.projectRate / source.sampleRate
        var channels: [Int: [Float]] = [:]
        for t in plan.targets {
            for c in t.inputChannels where channels[c] == nil {
                var data = [Float](repeating: 0, count: k)
                if c < ch { for i in 0..<k { data[i] = interleaved[i * ch + c] } }
                if let r = resamplers[c] {
                    var out = [Float]()
                    out.reserveCapacity(Int(Double(k) * r.ratio) + 64)
                    data.withUnsafeBufferPointer { r.process($0, output: &out) }
                    data = out
                }
                channels[c] = data
            }
        }
        append(channels)
    }

    private func flushResamplers() {
        guard !resamplers.isEmpty else { return }
        var channels: [Int: [Float]] = [:]
        for (c, r) in resamplers {
            var out = [Float]()
            r.flush(output: &out)
            // Keep the total length at deviceFrames × ratio.
            let expected = Int64(projectFramesExpected.rounded())
            let excess = Int(max(0, projectFramesSeen + Int64(out.count) - expected))
            if excess > 0 { out.removeLast(min(excess, out.count)) }
            channels[c] = out
        }
        append(channels)
    }

    private func append(_ channels: [Int: [Float]]) {
        let n = channels.values.first?.count ?? 0
        guard n > 0 else { return }
        var keep = [Bool](repeating: true, count: n)
        if var g = gate {
            // Frames before the record point (count-in/lead-in) are dropped when gating.
            let preRecord = plan.trimFrames
            let window = g.windowFrames
            var i = 0
            while i < n {
                let m = min(window, n - i)
                let absolute = projectFramesSeen + Int64(i)
                var level: Float = 0
                for data in channels.values { data.withBase { level = max(level, VectorOps.peak($0 + i, m)) } }
                let open = g.process(level: level, frames: m)
                let before = absolute < preRecord
                for j in i..<(i + m) { keep[j] = open && !before }
                i += m
            }
            gate = g
        }
        projectFramesSeen += Int64(n)
        let kept = keep.contains(false) ? keep.indices.filter { keep[$0] } : nil
        var appended = 0
        for (ti, t) in plan.targets.enumerated() {
            for (c, input) in t.inputChannels.enumerated() {
                guard var data = channels[input] else { continue }
                if let kept { data = kept.map { data[$0] } }
                appended = data.count
                do {
                    try writers[ti][c].append(data)
                } catch {
                    fail(error)
                }
                live.withLock { $0.tails[ti][c].append(contentsOf: data) }
            }
        }
        framesRecorded.add(Int64(appended), ordering: .relaxed)
        framesSinceFlush += Int64(appended)
        if Double(framesSinceFlush) >= plan.flushInterval * plan.projectRate { commit() }
    }

    private func fail(_ error: any Error) {
        let first = live.withLock { l -> Bool in
            defer { if l.failure == nil { l.failure = error.localizedDescription } }
            return l.failure == nil
        }
        if first { RecordingWriter.log.error("Recording write failed: \(error.localizedDescription, privacy: .public)") }
    }

    /// Writes pending samples as blocks, publishes the new sequences, updates the journal.
    private func commit() {
        framesSinceFlush = 0
        for row in writers {
            for w in row {
                do { try w.flush() } catch { fail(error) }
            }
        }
        let sequences = writers.map { $0.map(\.sequence) }
        live.withLock { l in
            l.sequences = sequences
            for ti in l.tails.indices { for c in l.tails[ti].indices { l.tails[ti][c].removeAll(keepingCapacity: true) } }
        }
        writeJournal(sequences)
    }

    private func writeJournal(_ sequences: [[SampleSequence]]) {
        let journal = RecordingJournal(sourceStart: plan.sourceStart, recordStart: plan.recordStart, sampleRate: plan.projectRate,
                                       takes: plan.targets.indices.map { RecordingJournal.Take(trackID: plan.targets[$0].trackID, name: plan.targets[$0].newTrackName ?? plan.targets[$0].clipName, channels: sequences[$0]) },
                                       created: Date())
        do {
            try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(journal).write(to: journalURL, options: .atomic)
        } catch {
            fail(error)
        }
    }

    private func makeResult() -> RecordingResult {
        let sr = plan.projectRate
        let gated = plan.soundActivation != nil
        let trim = gated ? 0 : plan.trimFrames
        var clips: [RecordingResult.RecordedClip] = []
        var newTracks: [Track] = []
        var start = plan.recordStart
        var duration = 0.0
        for (ti, t) in plan.targets.enumerated() {
            let sequences = writers[ti].map(\.sequence)
            let length = sequences.first?.length ?? 0
            guard length > trim else { continue }
            var clip = Clip(name: t.clipName, start: 0, sampleRate: sr, channels: sequences)
            clip.trimStart = trim
            clip.start = gated ? plan.recordStart : plan.sourceStart + Double(trim) / sr
            clip.crossfadeOverlaps = plan.punch != nil
            start = clip.start
            duration = max(duration, clip.duration)
            if let name = t.newTrackName {
                var track = Track.audio(name: name, channels: t.inputChannels.count)
                track.id = t.trackID
                track.inputChannels = t.inputChannels
                track.clips = [clip]
                newTracks.append(track)
            } else {
                clips.append(.init(trackID: t.trackID, clip: clip))
            }
        }
        let dropouts = live.withLock { $0.dropouts }
        return RecordingResult(clips: clips, newTracks: newTracks, dropouts: dropouts, startTime: start, duration: duration, punch: plan.punch, latencyCompensation: plan.latencyShift, recoveryJournal: journalURL)
    }

    /// The first error hit while writing blocks (disk full, …), if any.
    var writeError: String? { live.withLock { $0.failure } }
}

/// Level gate for sound-activated recording (10 ms windows).
struct SoundActivationGate {
    let open: Float
    let close: Float
    let holdFrames: Int
    let windowFrames: Int
    private(set) var isOpen = false
    private var belowFor = 0

    init(_ s: RecordingOptions.SoundActivation, sampleRate: Double) {
        open = Decibels.toLinear(Float(s.thresholdDB))
        close = Decibels.toLinear(Float(s.thresholdDB - s.hysteresisDB))
        holdFrames = Int(s.holdSeconds * sampleRate)
        windowFrames = max(Int(sampleRate * 0.01), 1)
    }

    /// Feeds one window's peak level; returns whether the window is kept.
    mutating func process(level: Float, frames: Int) -> Bool {
        if level >= open {
            isOpen = true
            belowFor = 0
        } else if isOpen {
            if level < close {
                belowFor += frames
                if belowFor > holdFrames { isOpen = false }
            } else {
                belowFor = 0
            }
        }
        return isOpen
    }
}
