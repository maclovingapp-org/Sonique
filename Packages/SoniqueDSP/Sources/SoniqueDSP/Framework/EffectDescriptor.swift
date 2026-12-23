import Foundation

/// Menu grouping for effects, generators and analyzers.
public enum EffectCategory: String, CaseIterable, Codable, Sendable {
    case volumeCompression = "Volume and Compression"
    case fading = "Fading"
    case pitchTempo = "Pitch and Tempo"
    case eqFilters = "EQ and Filters"
    case noiseRepair = "Noise Removal and Repair"
    case delayReverb = "Delay and Reverb"
    case distortionModulation = "Distortion and Modulation"
    case special = "Special"
    case spectral = "Spectral Tools"
    case vocal = "Vocal and Speech"
    case generator = "Generators"
    case analyzer = "Analyzers"
    case audioUnit = "Audio Units"
}

/// Whether a descriptor transforms audio, creates audio, or measures audio.
public enum EffectKind: String, Codable, Sendable { case effect, generator, analyzer }

/// A graph the effect sheet draws live while parameters change.
public struct ResponseCurve: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable { case frequencyResponse, transfer, timeDomain, shape }
    public var kind: Kind
    public var points: [CurvePoint]
    public var logX: Bool
    public var xRange: ClosedRange<Double>
    public var yRange: ClosedRange<Double>
    public var xLabel: String
    public var yLabel: String

    public init(kind: Kind, points: [CurvePoint], logX: Bool = false, xRange: ClosedRange<Double>, yRange: ClosedRange<Double>, xLabel: String = "", yLabel: String = "") {
        self.kind = kind
        self.points = points
        self.logX = logX
        self.xRange = xRange
        self.yRange = yRange
        self.xLabel = xLabel
        self.yLabel = yLabel
    }
}

/// A named parameter set; factory presets ship with the app, user presets are stored as JSON.
public struct EffectPreset: Codable, Sendable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var parameters: EffectParameters
    public var isFactory: Bool

    public init(_ name: String, _ parameters: EffectParameters, factory: Bool = true) {
        self.name = name
        self.parameters = parameters
        self.isFactory = factory
    }

    /// Convenience: a factory preset from numeric values only.
    public init(_ name: String, numbers: [String: Double]) {
        self.init(name, EffectParameters(numbers.mapValues { .number($0) }))
    }
}

/// Everything the app needs to know to list, configure, preview and run an effect.
public struct EffectDescriptor: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let category: EffectCategory
    public let kind: EffectKind
    public let summary: String
    public let params: [ParamSpec]
    public let factoryPresets: [EffectPreset]
    public let isRealtimeCapable: Bool
    public let changesLength: Bool
    public let requiresSpectralSelection: Bool
    public let requiresNoiseProfile: Bool
    public let needsSidechain: Bool
    /// Menu title follows Audacity naming; `isLegacy` groups it under a "Legacy" submenu.
    public let isLegacy: Bool
    public let makeOffline: @Sendable (EffectParameters) -> any OfflineProcessor
    public let makeRealtime: (@Sendable (EffectParameters) -> any RealtimeProcessor)?
    /// Generators that define their own length (DTMF, Rhythm Track) return it in seconds.
    public let intrinsicDuration: (@Sendable (EffectParameters, Double) -> Double?)?
    /// Live graph for the effect sheet (sample rate passed in).
    public let response: (@Sendable (EffectParameters, Double) -> ResponseCurve)?

    public init(
        id: String,
        name: String,
        category: EffectCategory,
        kind: EffectKind = .effect,
        summary: String,
        params: [ParamSpec],
        factoryPresets: [EffectPreset] = [],
        realtime: (@Sendable (EffectParameters) -> any RealtimeProcessor)? = nil,
        changesLength: Bool = false,
        requiresSpectralSelection: Bool = false,
        requiresNoiseProfile: Bool = false,
        needsSidechain: Bool = false,
        isLegacy: Bool = false,
        intrinsicDuration: (@Sendable (EffectParameters, Double) -> Double?)? = nil,
        response: (@Sendable (EffectParameters, Double) -> ResponseCurve)? = nil,
        offline: (@Sendable (EffectParameters) -> any OfflineProcessor)? = nil
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.kind = kind
        self.summary = summary
        self.params = params
        self.factoryPresets = factoryPresets
        self.isRealtimeCapable = realtime != nil
        self.changesLength = changesLength
        self.requiresSpectralSelection = requiresSpectralSelection
        self.requiresNoiseProfile = requiresNoiseProfile
        self.needsSidechain = needsSidechain
        self.isLegacy = isLegacy
        self.makeRealtime = realtime
        self.intrinsicDuration = intrinsicDuration
        self.response = response
        if let offline {
            self.makeOffline = offline
        } else if let realtime {
            self.makeOffline = { RealtimeOfflineAdapter(realtime($0)) }
        } else {
            preconditionFailure("EffectDescriptor \(id) needs an offline or realtime factory")
        }
    }

    /// Default parameters for a new instance.
    public var defaultParameters: EffectParameters { .defaults(for: params) }
}
