import Foundation
import SoniqueDSP

/// Kinds of track Sonique supports.
public enum TrackKind: String, Codable, Sendable, CaseIterable { case audio, label, time }

/// Curated track color swatches.
public enum TrackColor: String, Codable, Sendable, CaseIterable {
    case indigo, blue, cyan, teal, green, lime, yellow, orange, red, pink, purple, graphite

    /// Cycles through colors for new tracks.
    public static func automatic(index: Int) -> TrackColor {
        let order: [TrackColor] = [.green, .yellow, .purple, .blue, .teal, .orange, .pink, .indigo, .red, .cyan, .lime, .graphite]
        return order[index % order.count]
    }
}

public enum TrackViewMode: String, Codable, Sendable, CaseIterable { case waveform, spectrogram, multiview }
public enum WaveformScale: String, Codable, Sendable, CaseIterable { case linear, decibels }
public enum SampleDisplay: String, Codable, Sendable, CaseIterable { case stemPlot, connectDots }
public enum ClipStyle: String, Codable, Sendable, CaseIterable { case modern, classic, minimal }

/// Spectrogram rendering settings (per track, with a global default).
public struct SpectrogramSettings: Hashable, Codable, Sendable {
    public enum Algorithm: String, Codable, Sendable, CaseIterable { case frequencies, reassignment, pitchEAC }
    public enum Scale: String, Codable, Sendable, CaseIterable { case linear, logarithmic, mel, bark, erb, period }
    public enum Colormap: String, Codable, Sendable, CaseIterable { case roseus, colorClassic, grayscale, inverseGrayscale, viridis, magma, sonique }

    public var algorithm: Algorithm = .frequencies
    public var scale: Scale = .logarithmic
    public var windowSize: Int = 2048
    public var window: WindowFunction = .hann
    public var zeroPadding: Int = 1
    public var colormap: Colormap = .roseus
    public var gainDB: Double = 20
    public var rangeDB: Double = 80
    public var highBoostDBPerDecade: Double = 0
    public var minFrequency: Double = 20
    public var maxFrequency: Double = 20_000
    public var spectralSelection: Bool = true

    public init() {}

    public static let `default` = SpectrogramSettings()
}

/// How a track is drawn.
public struct TrackViewSettings: Hashable, Codable, Sendable {
    public var mode: TrackViewMode = .waveform
    public var waveformScale: WaveformScale = .linear
    public var dbRange: Double = 60
    public var sampleDisplay: SampleDisplay = .stemPlot
    public var clipStyle: ClipStyle = .modern
    public var showRMS: Bool = true
    public var halfWave: Bool = false
    /// Vertical amplitude zoom: visible range is ±`verticalZoom`.
    public var verticalZoom: Double = 1
    /// Fraction of height given to the waveform in multi-view.
    public var multiviewSplit: Double = 0.5
    public var spectrogram: SpectrogramSettings = .default

    public init() {}
}

/// Reference to a hosted Audio Unit in an effect chain.
public struct AudioUnitReference: Hashable, Codable, Sendable {
    public var type: UInt32
    public var subtype: UInt32
    public var manufacturer: UInt32
    public var name: String
    public var manufacturerName: String
    /// `fullState` property list, serialized.
    public var state: Data?

    public init(type: UInt32, subtype: UInt32, manufacturer: UInt32, name: String, manufacturerName: String, state: Data? = nil) {
        self.type = type
        self.subtype = subtype
        self.manufacturer = manufacturer
        self.name = name
        self.manufacturerName = manufacturerName
        self.state = state
    }
}

/// An effect in a real-time rack (track or master).
public struct EffectInstance: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    /// Built-in effect ID (`EffectRegistry`) or "au:" for Audio Units.
    public var effectID: String
    public var parameters: EffectParameters
    public var isEnabled: Bool
    /// 0 = dry, 1 = fully wet.
    public var wetDry: Double
    public var presetName: String?
    public var audioUnit: AudioUnitReference?

    public init(id: UUID = UUID(), effectID: String, parameters: EffectParameters, isEnabled: Bool = true, wetDry: Double = 1, audioUnit: AudioUnitReference? = nil) {
        self.id = id
        self.effectID = effectID
        self.parameters = parameters
        self.isEnabled = isEnabled
        self.wetDry = wetDry
        self.audioUnit = audioUnit
    }

    public static let audioUnitEffectID = "au"
    public var isAudioUnit: Bool { audioUnit != nil }
}

/// A label on a label track. Point labels have `start == end`.
public struct Label: Identifiable, Hashable, Codable, Sendable {
    public var id: LabelID
    public var start: Double
    public var end: Double
    public var text: String
    /// Optional spectral bounds (Audacity labels can carry frequency ranges).
    public var lowHz: Double?
    public var highHz: Double?

    public init(id: LabelID = UUID(), start: Double, end: Double? = nil, text: String) {
        self.id = id
        self.start = start
        self.end = max(end ?? start, start)
        self.text = text
    }

    public var isPoint: Bool { end - start < 1e-9 }
    public var duration: Double { end - start }
}

/// A track. Fields irrelevant to `kind` are left at defaults.
public struct Track: Identifiable, Hashable, Codable, Sendable {
    public var id: TrackID
    public var kind: TrackKind
    public var name: String
    public var color: TrackColor
    /// Height in points of the track lane.
    public var height: Double
    public var isCollapsed: Bool
    public var isLocked: Bool
    /// Tracks sharing a group move together when sync-lock is on.
    public var syncLockGroup: UUID?

    // Audio
    public var channelCount: Int
    public var gainDB: Double
    public var pan: Double
    public var isMuted: Bool
    public var isSoloed: Bool
    public var isArmed: Bool
    public var isMonitoring: Bool
    /// Device input channels (0-based) feeding each track channel when recording.
    public var inputChannels: [Int]
    public var clips: [Clip]
    public var effects: [EffectInstance]
    public var effectsBypassed: Bool
    public var view: TrackViewSettings

    // Label
    public var labels: [Label]

    // Time track
    /// Speed in percent of original (100 = normal).
    public var timeEnvelope: Envelope

    /// Default heights: 104 for a mono track, 132 for a stereo one.
    public static let defaultHeight: Double = 104
    public static let defaultStereoHeight: Double = 132

    public init(id: TrackID = UUID(), kind: TrackKind, name: String, channelCount: Int = 1, color: TrackColor = .indigo) {
        self.id = id
        self.kind = kind
        self.name = name
        self.color = color
        height = kind == .audio ? (channelCount >= 2 ? Track.defaultStereoHeight : Track.defaultHeight) : (kind == .label ? 64 : 96)
        isCollapsed = false
        isLocked = false
        syncLockGroup = nil
        self.channelCount = channelCount
        gainDB = 0
        pan = 0
        isMuted = false
        isSoloed = false
        isArmed = false
        isMonitoring = false
        inputChannels = Array(0..<channelCount)
        clips = []
        effects = []
        effectsBypassed = false
        view = TrackViewSettings()
        labels = []
        timeEnvelope = Envelope(points: [], defaultValue: 100, interpolation: .logarithmic, minValue: 10, maxValue: 1000)
    }

    public static func audio(name: String, channels: Int, color: TrackColor = .indigo) -> Track {
        Track(kind: .audio, name: name, channelCount: channels, color: color)
    }

    public static func labels(name: String = "Labels") -> Track {
        Track(kind: .label, name: name, channelCount: 0, color: .yellow)
    }

    public static func time() -> Track {
        Track(kind: .time, name: "Time Track", channelCount: 0, color: .graphite)
    }

    public var isStereo: Bool { channelCount == 2 }

    /// Start of the earliest clip/label.
    public var startTime: Double {
        switch kind {
        case .audio: clips.map(\.start).min() ?? 0
        case .label: labels.map(\.start).min() ?? 0
        case .time: 0
        }
    }

    /// End of the latest clip/label.
    public var endTime: Double {
        switch kind {
        case .audio: clips.map(\.end).max() ?? 0
        case .label: labels.map(\.end).max() ?? 0
        case .time: 0
        }
    }

    public func clip(id: ClipID) -> Clip? { clips.first { $0.id == id } }
    public func clipIndex(id: ClipID) -> Int? { clips.firstIndex { $0.id == id } }

    /// Topmost clip under time `t` (later clips draw on top).
    public func clip(at t: Double) -> Clip? { clips.last { $0.contains(t) } }

    /// Clips sorted by start time.
    public var sortedClips: [Clip] { clips.sorted { $0.start < $1.start } }

    public var blockIDs: Set<BlockID> { clips.reduce(into: Set()) { $0.formUnion($1.blockIDs) } }
}
