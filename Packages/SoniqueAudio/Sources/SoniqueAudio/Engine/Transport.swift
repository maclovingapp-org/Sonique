import Foundation

/// A timeline interval to play, in project samples. `end == .max` means "to the end".
struct PlaySegment: Equatable {
    var start: Int64
    var end: Int64
}

/// What to play: up to four segments in order (cut preview uses two), optionally looped.
struct PlayPlan: Equatable {
    private var s0 = PlaySegment(start: 0, end: .max)
    private var s1 = PlaySegment(start: 0, end: 0)
    private var s2 = PlaySegment(start: 0, end: 0)
    private var s3 = PlaySegment(start: 0, end: 0)
    private(set) var count = 0
    var loop = false
    /// When looping, the segment playback returns to (a lead-in segment before it plays once).
    var loopFrom = 0
    /// Stop when the last segment reaches the end of the project (plus plugin latency).
    var stopAtProjectEnd = true

    static let capacity = 4

    init() {}

    init(_ segments: [PlaySegment], loop: Bool = false, stopAtProjectEnd: Bool = true) {
        for s in segments.prefix(PlayPlan.capacity) where s.end > s.start { append(s) }
        self.loop = loop
        self.stopAtProjectEnd = stopAtProjectEnd
    }

    mutating func append(_ s: PlaySegment) {
        guard count < PlayPlan.capacity else { return }
        switch count {
        case 0: s0 = s
        case 1: s1 = s
        case 2: s2 = s
        default: s3 = s
        }
        count += 1
    }

    subscript(i: Int) -> PlaySegment {
        switch i {
        case 0: s0
        case 1: s1
        case 2: s2
        default: s3
        }
    }
}

/// Audio-thread transport state machine. Owned and mutated only by the render thread.
struct TransportRT {
    enum Phase: UInt8 { case stopped = 0, playing = 1, paused = 2 }

    var phase = Phase.stopped
    var plan = PlayPlan()
    var segment = 0
    /// Next timeline sample the mixer will render.
    var position: Int64 = 0
    var ended = false
    /// Play-at-speed factor (0.01 … 3).
    var speed: Double = 1
    /// Scrubbing: signed speed in timeline seconds per second.
    var scrubbing = false
    var scrubVelocity: Double = 0
    var seekMode = false
    /// Timeline sample where recording is placed (count-in clicks anchor here); .max = none.
    var recordStart: Int64 = .max
    var countInBeats = 0

    var direction: Int64 { scrubbing && scrubVelocity < 0 ? -1 : 1 }

    /// Signed-magnitude speed factor excluding the time track.
    var baseSpeed: Double { scrubbing ? abs(scrubVelocity) : speed }

    mutating func start(_ p: PlayPlan) {
        plan = p
        segment = 0
        position = p.count > 0 ? p[0].start : 0
        ended = p.count == 0
        phase = ended ? .stopped : .playing
        scrubbing = false
    }

    /// Next contiguous run to render going forward (nil when the plan is exhausted).
    mutating func nextRun(maxFrames: Int, projectEnd: Int64) -> (start: Int64, count: Int)? {
        if scrubbing {
            if direction < 0 {
                guard position > 0 else { return nil }
                let n = Int(min(Int64(maxFrames), position))
                return (position - Int64(n), n)
            }
            return (position, maxFrames)
        }
        var guardCount = 0
        while segment < plan.count {
            let seg = plan[segment]
            var end = seg.end
            if plan.stopAtProjectEnd && !plan.loop && segment == plan.count - 1 { end = min(end, projectEnd) }
            if position < end {
                // Open-ended segments use Int64.max as their end; subtracting a negative position would overflow.
                let (left, overflow) = end.subtractingReportingOverflow(position)
                return (position, overflow ? maxFrames : Int(min(Int64(maxFrames), left)))
            }
            segment += 1
            if segment >= plan.count && plan.loop { segment = min(plan.loopFrom, plan.count - 1) }
            guardCount += 1
            if guardCount > PlayPlan.capacity * 2 { break }
            if segment < plan.count { position = plan[segment].start }
        }
        ended = true
        return nil
    }

    /// Advances after rendering a run of `count` frames.
    mutating func advance(_ count: Int) {
        position += direction * Int64(count)
    }

    /// Moves the play position; keeps the current segment when the target lies inside it.
    mutating func seek(to sample: Int64) {
        position = max(sample, scrubbing ? 0 : Int64.min / 4)
        for i in RTRange(0, plan.count) where plan[i].start <= sample && sample < plan[i].end {
            segment = i
            return
        }
    }
}

/// Commands posted from the main actor to the render thread.
struct EngineCommand {
    enum Kind: UInt8 {
        case play, stop, pause, resume, seek, setSpeed
        case scrubStart, scrubUpdate, scrubStop
    }

    var kind: Kind
    var plan = PlayPlan()
    var value: Double = 0
    var sample: Int64 = 0
    /// For `.play`: start capturing input when playback starts.
    var capture = false
    var recordStart: Int64 = .max
    var countInBeats = 0

    init(_ kind: Kind) { self.kind = kind }
}
