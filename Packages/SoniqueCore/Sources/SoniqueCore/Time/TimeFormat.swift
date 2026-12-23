import Foundation

/// Context needed to format/parse beat-based and sample-based times.
public struct TimeContext: Hashable, Sendable {
    public var sampleRate: Double
    public var tempo: Double
    public var timeSignature: TimeSignature

    public init(sampleRate: Double = 48_000, tempo: Double = 120, timeSignature: TimeSignature = TimeSignature()) {
        self.sampleRate = sampleRate
        self.tempo = tempo
        self.timeSignature = timeSignature
    }

    public var secondsPerBeat: Double { 60 / tempo * (4 / Double(timeSignature.lower)) }
}

/// Timeline readout formats (the Audacity set plus Beats & Bars).
public enum TimeFormat: String, Codable, Sendable, CaseIterable, Identifiable {
    case hhmmss = "hh:mm:ss"
    case hhmmssMilliseconds = "hh:mm:ss + milliseconds"
    case hhmmssSamples = "hh:mm:ss + samples"
    case samples = "samples"
    case seconds = "seconds"
    case hhmmssFilm = "hh:mm:ss + film frames (24 fps)"
    case hhmmssNTSC = "hh:mm:ss + NTSC frames (29.97 fps)"
    case hhmmssPAL = "hh:mm:ss + PAL frames (25 fps)"
    case cdda = "hh:mm:ss + CDDA frames (75 fps)"
    case beatsAndBars = "bar:beat:tick"

    public var id: String { rawValue }

    /// Short name for compact pickers.
    public var shortName: String {
        switch self {
        case .hhmmss: "hh:mm:ss"
        case .hhmmssMilliseconds: "hh:mm:ss.ms"
        case .hhmmssSamples: "hh:mm:ss+samples"
        case .samples: "Samples"
        case .seconds: "Seconds"
        case .hhmmssFilm: "Film 24"
        case .hhmmssNTSC: "NTSC 29.97"
        case .hhmmssPAL: "PAL 25"
        case .cdda: "CDDA 75"
        case .beatsAndBars: "Bars & Beats"
        }
    }

    var framesPerSecond: Double? {
        switch self {
        case .hhmmssFilm: 24
        case .hhmmssNTSC: 30000.0 / 1001.0
        case .hhmmssPAL: 25
        case .cdda: 75
        default: nil
        }
    }

    public static let ticksPerBeat = 480

    /// Formats `seconds` for display.
    public func format(_ seconds: Double, context: TimeContext = TimeContext()) -> String {
        let t = max(seconds, 0)
        func hms(_ whole: Int) -> String {
            String(format: "%02d:%02d:%02d", whole / 3600, (whole / 60) % 60, whole % 60)
        }
        switch self {
        case .hhmmss:
            return hms(Int(t))
        case .hhmmssMilliseconds:
            let ms = Int((t * 1000).rounded(.down))
            return hms(ms / 1000) + String(format: ".%03d", ms % 1000)
        case .hhmmssSamples:
            let total = Int64((t * context.sampleRate).rounded(.down))
            let sr = Int64(context.sampleRate)
            return hms(Int(total / sr)) + " + \(total % sr)"
        case .samples:
            return String(Int64((t * context.sampleRate).rounded(.down)))
        case .seconds:
            return String(format: "%.3f s", t)
        case .hhmmssFilm, .hhmmssNTSC, .hhmmssPAL, .cdda:
            let fps = framesPerSecond ?? 25
            let totalFrames = Int((t * fps).rounded(.down))
            let fpsInt = Int(fps.rounded())
            let whole = totalFrames / fpsInt
            let sep = self == .hhmmssNTSC ? ";" : ":"
            return hms(whole) + sep + String(format: "%02d", totalFrames % fpsInt)
        case .beatsAndBars:
            let beats = t / context.secondsPerBeat
            let upper = max(context.timeSignature.upper, 1)
            let bar = Int(beats) / upper + 1
            let beat = Int(beats) % upper + 1
            let tick = Int(((beats - beats.rounded(.down)) * Double(TimeFormat.ticksPerBeat)).rounded(.down))
            return String(format: "%03d.%d.%03d", bar, beat, tick)
        }
    }

    /// Parses user input in this format back to seconds. Accepts partial input
    /// (e.g. "1:30" in hh:mm:ss means 1 min 30 s) and plain seconds as a fallback.
    public func parse(_ text: String, context: TimeContext = TimeContext()) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let splitDots = self == .beatsAndBars
        let numbers = trimmed.split { !($0.isNumber || ($0 == "." && !splitDots)) }.compactMap { Double($0) }
        guard !numbers.isEmpty else { return nil }
        switch self {
        case .samples:
            return numbers[0] / context.sampleRate
        case .seconds:
            return numbers[0]
        case .beatsAndBars:
            let bar = numbers[0], beat = numbers.count > 1 ? numbers[1] : 1, tick = numbers.count > 2 ? numbers[2] : 0
            let beats = (bar - 1) * Double(context.timeSignature.upper) + (beat - 1) + tick / Double(TimeFormat.ticksPerBeat)
            return max(beats, 0) * context.secondsPerBeat
        case .hhmmssSamples:
            var n = numbers
            let samples = n.count >= 4 ? n.removeLast() : 0
            return TimeFormat.hmsValue(n) + samples / context.sampleRate
        case .hhmmssFilm, .hhmmssNTSC, .hhmmssPAL, .cdda:
            var n = numbers
            let frames = n.count >= 4 ? n.removeLast() : 0
            let fps = framesPerSecond ?? 25
            // Frame labels count at the nominal integer rate (non-drop timecode).
            return (TimeFormat.hmsValue(n) * fps.rounded() + frames) / fps
        case .hhmmss, .hhmmssMilliseconds:
            return TimeFormat.hmsValue(numbers)
        }
    }

    private static func hmsValue(_ parts: [Double]) -> Double {
        parts.reduce(0) { $0 * 60 + $1 }
    }
}

/// Grid used for snapping edits.
public enum SnapMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case off = "Off"
    case bar = "Bar"
    case beat = "Beat"
    case half = "1/2"
    case quarter = "1/4"
    case eighth = "1/8"
    case sixteenth = "1/16"
    case thirtySecond = "1/32"
    case eighthTriplet = "1/8 triplet"
    case sixteenthTriplet = "1/16 triplet"
    case seconds = "Seconds"
    case deciseconds = "Deciseconds"
    case centiseconds = "Centiseconds"
    case milliseconds = "Milliseconds"
    case samples = "Samples"
    case filmFrames = "Film frames"
    case ntscFrames = "NTSC frames"
    case palFrames = "PAL frames"
    case cddaFrames = "CDDA frames"

    public var id: String { rawValue }

    /// Grid spacing in seconds, or nil when snapping is off.
    public func quantum(_ c: TimeContext) -> Double? {
        let whole = 4 * c.secondsPerBeat * Double(c.timeSignature.lower) / 4
        switch self {
        case .off: return nil
        case .bar: return c.secondsPerBeat * Double(c.timeSignature.upper)
        case .beat: return c.secondsPerBeat
        case .half: return whole / 2
        case .quarter: return whole / 4
        case .eighth: return whole / 8
        case .sixteenth: return whole / 16
        case .thirtySecond: return whole / 32
        case .eighthTriplet: return whole / 12
        case .sixteenthTriplet: return whole / 24
        case .seconds: return 1
        case .deciseconds: return 0.1
        case .centiseconds: return 0.01
        case .milliseconds: return 0.001
        case .samples: return 1 / c.sampleRate
        case .filmFrames: return 1 / 24
        case .ntscFrames: return 1001.0 / 30000.0
        case .palFrames: return 1 / 25
        case .cddaFrames: return 1 / 75
        }
    }

    /// Rounds `t` to the nearest grid line.
    public func snap(_ t: Double, _ c: TimeContext) -> Double {
        guard let q = quantum(c), q > 0 else { return t }
        return (t / q).rounded() * q
    }
}
