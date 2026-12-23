import Foundation
import SoniqueCore

/// One ruler tick / grid line.
public struct TimelineTick: Hashable, Sendable {
    public var time: Double
    public var level: Int          // 0 = major (labelled), 1 = minor, 2 = sub-minor
    public var label: String?
}

/// Computes "nice" ruler ticks for any time format and zoom.
public enum TimelineGrid {
    static let niceSeconds: [Double] = [
        0.000_02, 0.000_05, 0.0001, 0.0002, 0.0005, 0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.5,
        1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200,
    ]

    /// Major tick spacing so labels are ≥ `minLabelSpacing` points apart.
    static func majorStep(pps: Double, minLabelSpacing: Double, format: TimeFormat, context: TimeContext) -> Double {
        let minSeconds = minLabelSpacing / pps
        switch format {
        case .samples:
            let sampleStep = pow(10, ceil(log10(max(minSeconds * context.sampleRate, 1))))
            return sampleStep / context.sampleRate
        case .hhmmssFilm, .hhmmssNTSC, .hhmmssPAL, .cdda:
            let fps: Double = format == .hhmmssFilm ? 24 : (format == .hhmmssPAL ? 25 : (format == .cdda ? 75 : 30000.0 / 1001.0))
            let frame = 1 / fps
            if minSeconds <= frame { return frame }
            for k in [2.0, 5, 10, fps.rounded() / 2] where frame * k >= minSeconds { return frame * k }
            return niceSeconds.first { $0 >= minSeconds } ?? 3600
        case .beatsAndBars:
            let beat = context.secondsPerBeat
            let bar = beat * Double(max(context.timeSignature.upper, 1))
            for sub in [1.0 / 16, 1.0 / 8, 1.0 / 4, 1.0 / 2] where beat * sub >= minSeconds { return beat * sub }
            if beat >= minSeconds { return beat }
            var bars = 1.0
            while bar * bars < minSeconds { bars *= 2 }
            return bar * bars
        default:
            return niceSeconds.first { $0 >= minSeconds } ?? 3600
        }
    }

    /// Ticks covering `range`.
    public static func ticks(range: TimeRange, pps: Double, format: TimeFormat, context: TimeContext, minLabelSpacing: Double = 90) -> [TimelineTick] {
        guard pps > 0, range.duration > 0 else { return [] }
        let major = majorStep(pps: pps, minLabelSpacing: minLabelSpacing, format: format, context: context)
        let minorDiv = major * pps >= 400 ? 10 : (major * pps >= 160 ? 5 : 2)
        let minor = major / Double(minorDiv)
        var out = [TimelineTick]()
        let first = floor(max(range.start, 0) / minor)
        let last = ceil(range.end / minor)
        guard last - first < 5000 else { return [] }
        var i = first
        while i <= last {
            let t = i * minor
            let isMajor = abs((t / major).rounded() * major - t) < minor * 0.01
            out.append(TimelineTick(time: t, level: isMajor ? 0 : 1, label: isMajor ? label(t, major: major, format: format, context: context) : nil))
            i += 1
        }
        return out
    }

    /// Compact label for a tick (drops redundant hours/decimals).
    static func label(_ t: Double, major: Double, format: TimeFormat, context: TimeContext) -> String {
        switch format {
        case .beatsAndBars:
            let beats = t / context.secondsPerBeat
            let upper = max(context.timeSignature.upper, 1)
            let bar = Int((beats / Double(upper)).rounded(.down)) + 1
            let beat = Int(beats.rounded(.down)) % upper + 1
            let frac = beats - beats.rounded(.down)
            if frac > 0.001 { return "\(bar).\(beat).\(Int((frac * Double(TimeFormat.ticksPerBeat)).rounded()))" }
            return beat == 1 ? "\(bar)" : "\(bar).\(beat)"
        case .samples:
            return String(Int64((t * context.sampleRate).rounded()))
        case .seconds:
            return major < 0.01 ? String(format: "%.4f", t) : (major < 1 ? String(format: "%.2f", t) : String(format: "%.0f", t))
        case .hhmmssFilm, .hhmmssNTSC, .hhmmssPAL, .cdda:
            return format.format(t, context: context)
        default:
            let whole = Int(t.rounded(.down))
            let h = whole / 3600, m = (whole / 60) % 60, s = whole % 60
            let base = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
            if major >= 1 { return base }
            let decimals = major >= 0.1 ? 1 : (major >= 0.01 ? 2 : 3)
            let frac = t - Double(whole)
            let fracText = String(format: "%.\(decimals)f", frac)
            return base + fracText.drop { $0 == "0" }
        }
    }
}
