import CryptoKit
import Foundation
import SoniqueDSP
import Synchronization

/// A painted stroke of the Spectral Brush, stored non-destructively on the clip.
public struct SpectralMaskStroke: Hashable, Codable, Sendable {
    /// Clip-local seconds (see `Clip.localTime`).
    public var startTime: Double
    public var endTime: Double
    public var lowHz: Double
    public var highHz: Double
    /// Attenuation in dB (negative).
    public var gainDB: Double
    /// Soft-edge width as a fraction of the region size.
    public var feather: Double

    public init(startTime: Double, endTime: Double, lowHz: Double, highHz: Double, gainDB: Double = -30, feather: Double = 0.15) {
        self.startTime = startTime
        self.endTime = endTime
        self.lowHz = lowHz
        self.highHz = highHz
        self.gainDB = gainDB
        self.feather = feather
    }
}

/// Audio rendered from a clip whose playback differs from its raw source
/// (stretch, speed, pitch, spectral mask or different sample rate).
public struct ClipRenderCache: Hashable, Codable, Sendable {
    /// Hash of every parameter that affects the render.
    public var key: String
    /// Full-source render at the project rate (trims are applied at playback).
    public var channels: [SampleSequence]
    public var sampleRate: Double

    public init(key: String, channels: [SampleSequence], sampleRate: Double) {
        self.key = key
        self.channels = channels
        self.sampleRate = sampleRate
    }
}

/// Clip color palette (Audacity 4 style clip colors).
public enum ClipColor: String, Codable, Sendable, CaseIterable {
    case track, indigo, blue, teal, green, yellow, orange, red, pink, purple, graphite
}

/// An audio clip: a window onto immutable sample sequences plus non-destructive processing.
public struct Clip: Identifiable, Hashable, Codable, Sendable {
    public var id: ClipID
    public var name: String
    public var color: ClipColor
    /// Timeline position (seconds) of the first *visible* sample.
    public var start: Double
    /// Sample rate of the source sequences.
    public var sampleRate: Double
    /// One sequence per channel, all the same length.
    public var channels: [SampleSequence]
    /// Hidden source samples at each end (recoverable by extending the clip).
    public var trimStart: Int64
    public var trimEnd: Int64
    /// Time-stretch ratio (duration multiplier, pitch preserved). 1 = none.
    public var stretch: Double
    /// Resample speed (changes pitch and duration). 1 = none.
    public var speed: Double
    /// Pitch shift in cents (duration preserved).
    public var pitchCents: Double
    public var gainDB: Double
    /// Volume automation; times are clip-local seconds (see `localTime(at:)`).
    public var envelope: Envelope
    public var fadeIn: Fade
    public var fadeOut: Fade
    public var spectralMask: [SpectralMaskStroke]
    public var isLocked: Bool
    public var groupID: UUID?
    /// When clips overlap, crossfade automatically instead of the top clip winning.
    public var crossfadeOverlaps: Bool
    public var renderCache: ClipRenderCache?

    public init(
        id: ClipID = UUID(),
        name: String,
        start: Double,
        sampleRate: Double,
        channels: [SampleSequence],
        color: ClipColor = .track
    ) {
        self.id = id
        self.name = name
        self.color = color
        self.start = start
        self.sampleRate = sampleRate
        self.channels = channels
        trimStart = 0
        trimEnd = 0
        stretch = 1
        speed = 1
        pitchCents = 0
        gainDB = 0
        envelope = Envelope()
        fadeIn = .none
        fadeOut = .none
        spectralMask = []
        isLocked = false
        groupID = nil
        crossfadeOverlaps = true
        renderCache = nil
    }

    public var channelCount: Int { channels.count }
    /// Total source samples per channel (including trimmed parts).
    public var sourceLength: Int64 { channels.first?.length ?? 0 }
    /// Visible source samples.
    public var visibleSourceLength: Int64 { max(sourceLength - trimStart - trimEnd, 0) }
    /// Timeline seconds per source sample.
    public var timelineSecondsPerSample: Double { stretch / (speed * sampleRate) }
    /// Visible duration on the timeline.
    public var duration: Double { Double(visibleSourceLength) * timelineSecondsPerSample }
    public var end: Double { start + duration }
    /// Timeline position where the untrimmed source would begin.
    public var sourceStart: Double { start - Double(trimStart) * timelineSecondsPerSample }
    /// Timeline position where the untrimmed source would end.
    public var sourceEnd: Double { sourceStart + Double(sourceLength) * timelineSecondsPerSample }

    /// Seconds since the untrimmed source start — the time base for envelopes and masks.
    @inline(__always) public func localTime(at t: Double) -> Double { t - sourceStart }

    /// Fractional source sample index for a timeline time.
    @inline(__always) public func sourcePosition(at t: Double) -> Double { (t - sourceStart) / timelineSecondsPerSample }

    /// Timeline time for a source sample index.
    @inline(__always) public func timelineTime(ofSample s: Double) -> Double { sourceStart + s * timelineSecondsPerSample }

    public func contains(_ t: Double) -> Bool { t >= start && t < end }

    /// True if playback needs a pre-rendered cache rather than reading raw samples.
    public func needsRender(projectRate: Double) -> Bool {
        stretch != 1 || speed != 1 || pitchCents != 0 || !spectralMask.isEmpty || sampleRate != projectRate
    }

    /// Identity of the audio a render would produce (cache key). Stable across launches.
    public func renderKey(projectRate: Double) -> String {
        RenderKeyInput(channels: channels, stretch: stretch, speed: speed, pitchCents: pitchCents, sampleRate: sampleRate, projectRate: projectRate, mask: spectralMask).key
    }

    /// Whether the cache is current for playback.
    public func hasValidCache(projectRate: Double) -> Bool {
        guard let c = renderCache else { return false }
        return c.sampleRate == projectRate && c.key == renderKey(projectRate: projectRate)
    }

    /// Combined static gain × envelope × fades at timeline time `t` (linear).
    public func gain(at t: Double) -> Double {
        var g = Decibels.toLinear(gainDB)
        g *= envelope.value(at: localTime(at: t))
        if fadeIn.length > 0, t < start + fadeIn.length {
            g *= fadeIn.shape.gain((t - start) / fadeIn.length)
        }
        if fadeOut.length > 0, t > end - fadeOut.length {
            g *= fadeOut.shape.gain((end - t) / fadeOut.length)
        }
        return g
    }

    /// All stored blocks this clip references (sources and render cache).
    public var blockIDs: Set<BlockID> {
        var s = Set<BlockID>()
        for c in channels { s.formUnion(c.blockIDs) }
        if let r = renderCache { for c in r.channels { s.formUnion(c.blockIDs) } }
        return s
    }
}

/// Everything a clip's render depends on. The key is asked for on every timeline redraw and engine rebuild,
/// and encoding an hour-long clip's block list takes milliseconds, so finished keys are remembered.
private struct RenderKeyInput: Encodable, Hashable {
    let channels: [SampleSequence]
    let stretch, speed, pitchCents, sampleRate, projectRate: Double
    let mask: [SpectralMaskStroke]

    private static let known = Mutex<[RenderKeyInput: String]>([:])
    private static let limit = 512

    var key: String {
        if let k = Self.known.withLock({ $0[self] }) { return k }
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        let data = (try? enc.encode(self)) ?? Data()
        let k = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
        Self.known.withLock { all in
            if all.count >= Self.limit { all.removeAll(keepingCapacity: true) }
            all[self] = k
        }
        return k
    }

    /// A few distinguishing values: `==` settles the rest, and is instant for arrays that share storage.
    func hash(into h: inout Hasher) {
        h.combine(stretch)
        h.combine(speed)
        h.combine(pitchCents)
        h.combine(sampleRate)
        h.combine(projectRate)
        h.combine(mask.count)
        for c in channels {
            h.combine(c.length)
            h.combine(c.blocks.count)
            h.combine(c.blocks.first)
            h.combine(c.blocks.last)
        }
    }
}
