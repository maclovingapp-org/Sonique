import AudioToolbox
import Foundation
import SoniqueDSP

/// A snapshot of one `AUParameter` for the generic editor.
public struct AudioUnitParameterDescription: Identifiable, Hashable, Sendable {
    public var id: AUParameterAddress { address }
    public var address: AUParameterAddress
    public var identifier: String
    /// Dotted path from the tree root ("eq.band1.gain").
    public var keyPath: String
    public var name: String
    /// Group names from the root to this parameter.
    public var groupPath: [String]
    /// Raw `AudioUnitParameterUnit`.
    public var unitRawValue: UInt32
    /// Custom unit label for `.customUnit` parameters.
    public var unitName: String?
    public var minValue: AUValue
    public var maxValue: AUValue
    /// Value at instantiation (Audio Units do not publish defaults separately).
    public var defaultValue: AUValue
    /// Names for indexed parameters (value 0…n-1).
    public var valueStrings: [String]?
    /// Raw `AudioUnitParameterOptions`.
    public var flagsRawValue: UInt32

    init(_ parameter: AUParameter, groupPath: [String], defaultValue: AUValue?) {
        address = parameter.address
        identifier = parameter.identifier
        keyPath = parameter.keyPath
        name = parameter.displayName
        self.groupPath = groupPath
        unitRawValue = parameter.unit.rawValue
        unitName = parameter.unitName
        minValue = parameter.minValue
        maxValue = parameter.maxValue
        self.defaultValue = defaultValue ?? parameter.value
        valueStrings = parameter.valueStrings
        flagsRawValue = parameter.flags.rawValue
    }

    public var unit: AudioUnitParameterUnit { AudioUnitParameterUnit(rawValue: unitRawValue) ?? .generic }
    public var flags: AudioUnitParameterOptions { AudioUnitParameterOptions(rawValue: flagsRawValue) }

    public var isReadable: Bool { flags.contains(.flag_IsReadable) }
    public var isWritable: Bool { flags.contains(.flag_IsWritable) }
    public var isLogarithmic: Bool { flags.contains(.flag_DisplayLogarithmic) }
    public var isBoolean: Bool { unit == .boolean }
    /// Indexed parameters are shown as pop-up menus.
    public var isIndexed: Bool { unit == .indexed || (valueStrings?.isEmpty == false) }
    public var canRamp: Bool { flags.contains(.flag_CanRamp) }

    /// Clamps into `minValue…maxValue` (and rounds indexed/boolean values).
    public func clamp(_ value: AUValue) -> AUValue {
        let v = min(max(value, minValue), maxValue)
        return isIndexed || isBoolean ? v.rounded() : v
    }

    /// Sonique's display unit for this parameter.
    public var paramUnit: ParamUnit {
        switch unit {
        case .decibels, .mixerFaderCurve1: .decibels
        case .hertz, .absoluteCents: .hertz
        case .seconds: .seconds
        case .milliseconds: .milliseconds
        case .percent, .equalPowerCrossfade: .percent
        case .relativeSemiTones, .midiNoteNumber: .semitones
        case .cents: .cents
        case .ratio: .ratio
        case .BPM: .bpm
        case .sampleFrames: .samples
        case .degrees, .phase: .degrees
        case .octaves: .octaves
        case .rate: .factor
        default: .none
        }
    }

    /// The equivalent Sonique parameter spec, so the generic editor can reuse the built-in effect controls.
    public var spec: ParamSpec {
        let kind: ParamKind
        if isBoolean {
            kind = .toggle(default: defaultValue >= 0.5)
        } else if let options = valueStrings, !options.isEmpty, minValue == 0 {
            kind = .choice(options: options, default: Int(defaultValue.rounded()))
        } else if unit == .indexed {
            kind = .integer(min: Int(minValue), max: Int(maxValue), default: Int(defaultValue.rounded()))
        } else {
            kind = .number(min: Double(minValue), max: Double(maxValue), default: Double(defaultValue), unit: paramUnit, scale: isLogarithmic && minValue > 0 ? .logarithmic : .linear)
        }
        let group = groupPath.isEmpty ? nil : groupPath.joined(separator: " ▸ ")
        return ParamSpec(String(address), name, kind, help: unitName ?? "", group: group, advanced: !isWritable)
    }
}
