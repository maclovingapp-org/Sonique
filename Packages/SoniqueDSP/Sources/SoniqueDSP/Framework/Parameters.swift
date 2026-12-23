import Foundation

/// The unit a numeric parameter is displayed and entered in.
public enum ParamUnit: String, Codable, Sendable, Hashable {
    case none, decibels, hertz, seconds, milliseconds, percent, semitones, cents
    case ratio, bpm, samples, degrees, lufs, octaves, factor, beats, dbPerOctave

    /// Short suffix used by numeric entry fields.
    public var symbol: String {
        switch self {
        case .none, .factor: ""
        case .decibels: "dB"
        case .hertz: "Hz"
        case .seconds: "s"
        case .milliseconds: "ms"
        case .percent: "%"
        case .semitones: "st"
        case .cents: "ct"
        case .ratio: ":1"
        case .bpm: "BPM"
        case .samples: "smp"
        case .degrees: "°"
        case .lufs: "LUFS"
        case .octaves: "oct"
        case .beats: "beats"
        case .dbPerOctave: "dB/oct"
        }
    }
}

/// How a slider maps its position to a numeric value.
public enum ParamScale: String, Codable, Sendable, Hashable { case linear, logarithmic }

/// A point on a user-drawn curve (Filter Curve EQ, Graphic EQ, envelopes).
public struct CurvePoint: Codable, Sendable, Hashable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// The type and range of an effect parameter.
public enum ParamKind: Sendable, Hashable {
    case number(min: Double, max: Double, default: Double, unit: ParamUnit = .none, scale: ParamScale = .linear, step: Double? = nil)
    case integer(min: Int, max: Int, default: Int, unit: ParamUnit = .none)
    case choice(options: [String], default: Int)
    case toggle(default: Bool)
    case text(default: String)
    case curve(default: [CurvePoint])
}

/// Declarative description of one effect parameter; the UI builds its controls from these.
public struct ParamSpec: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let kind: ParamKind
    public let help: String
    public let group: String?
    public let isAdvanced: Bool

    public init(_ id: String, _ name: String, _ kind: ParamKind, help: String = "", group: String? = nil, advanced: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.help = help
        self.group = group
        self.isAdvanced = advanced
    }

    /// The value a fresh effect instance starts with.
    public var defaultValue: ParamValue {
        switch kind {
        case let .number(_, _, d, _, _, _): .number(d)
        case let .integer(_, _, d, _): .number(Double(d))
        case let .choice(_, d): .number(Double(d))
        case let .toggle(d): .number(d ? 1 : 0)
        case let .text(d): .text(d)
        case let .curve(d): .curve(d)
        }
    }

    /// Clamps a numeric value into this parameter's legal range.
    public func clamp(_ value: Double) -> Double {
        switch kind {
        case let .number(lo, hi, _, _, _, _): Swift.min(Swift.max(value, lo), hi)
        case let .integer(lo, hi, _, _): Swift.min(Swift.max(value.rounded(), Double(lo)), Double(hi))
        case let .choice(options, _): Swift.min(Swift.max(value.rounded(), 0), Double(Swift.max(options.count - 1, 0)))
        case .toggle: value >= 0.5 ? 1 : 0
        case .text, .curve: value
        }
    }
}

/// A stored parameter value.
public enum ParamValue: Sendable, Hashable, Codable {
    case number(Double)
    case text(String)
    case curve([CurvePoint])

    public var number: Double? {
        if case let .number(v) = self { return v }
        return nil
    }

    public var text: String? {
        if case let .text(v) = self { return v }
        return nil
    }

    public var curve: [CurvePoint]? {
        if case let .curve(v) = self { return v }
        return nil
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let d = try? c.decode(Double.self) {
            self = .number(d)
        } else if let s = try? c.decode(String.self) {
            self = .text(s)
        } else {
            self = .curve(try c.decode([CurvePoint].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case let .number(v): try c.encode(v)
        case let .text(v): try c.encode(v)
        case let .curve(v): try c.encode(v)
        }
    }
}

/// A bag of parameter values keyed by `ParamSpec.id`.
public struct EffectParameters: Codable, Sendable, Hashable {
    public var values: [String: ParamValue]

    public init(_ values: [String: ParamValue] = [:]) { self.values = values }

    /// Parameters populated with each spec's default.
    public static func defaults(for specs: [ParamSpec]) -> EffectParameters {
        var p = EffectParameters()
        for s in specs { p.values[s.id] = s.defaultValue }
        return p
    }

    public subscript(_ id: String) -> ParamValue? {
        get { values[id] }
        set { values[id] = newValue }
    }

    public func number(_ id: String, _ fallback: Double = 0) -> Double { values[id]?.number ?? fallback }
    public func int(_ id: String, _ fallback: Int = 0) -> Int { Int((values[id]?.number ?? Double(fallback)).rounded()) }
    public func bool(_ id: String, _ fallback: Bool = false) -> Bool { (values[id]?.number).map { $0 >= 0.5 } ?? fallback }
    public func text(_ id: String, _ fallback: String = "") -> String { values[id]?.text ?? fallback }
    public func curve(_ id: String) -> [CurvePoint] { values[id]?.curve ?? [] }

    public mutating func set(_ id: String, _ value: Double) { values[id] = .number(value) }
    public mutating func set(_ id: String, _ value: String) { values[id] = .text(value) }
    public mutating func set(_ id: String, _ value: [CurvePoint]) { values[id] = .curve(value) }

    /// Returns a copy with missing keys filled from `specs` defaults and numbers clamped.
    public func normalized(for specs: [ParamSpec]) -> EffectParameters {
        var p = self
        for s in specs {
            if let v = p.values[s.id], case let .number(n) = v {
                p.values[s.id] = .number(s.clamp(n))
            } else if p.values[s.id] == nil {
                p.values[s.id] = s.defaultValue
            }
        }
        return p
    }
}
