import AudioToolbox
import Foundation
import Observation
import SoniqueDSP
import Synchronization

/// Observable parameter tree of a hosted Audio Unit, driving Sonique's generic AU editor.
///
/// Values set here reach the unit immediately (`AUParameter.setValue`). Changes made by the plug-in
/// itself (its own UI, automation, preset loads) arrive through a parameter-tree observer and are
/// coalesced onto the main actor, so SwiftUI updates at most once per run-loop turn.
@MainActor @Observable
public final class AudioUnitParameterModel {
    /// A node of the parameter tree: a group with children or a parameter.
    public indirect enum Node: Identifiable, Hashable, Sendable {
        case group(id: String, name: String, children: [Node])
        case parameter(AudioUnitParameterDescription)

        public var id: String {
            switch self {
            case let .group(id, _, _): "group:\(id)"
            case let .parameter(p): "param:\(p.address)"
            }
        }
    }

    public let host: AudioUnitHost
    /// The tree as the plug-in groups it.
    public private(set) var nodes: [Node] = []
    /// Every parameter in tree order.
    public private(set) var parameters: [AudioUnitParameterDescription] = []
    /// Current values by address.
    public private(set) var values: [AUParameterAddress: AUValue] = [:]

    @ObservationIgnored private var tree: AUParameterTree?
    @ObservationIgnored private var token: AUParameterObserverToken?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private let inbox = ParameterInbox()

    public init(host: AudioUnitHost) {
        self.host = host
        rebuild()
        let unit = host.audioUnit
        observations.append(unit.observe(\.parameterTree, options: []) { @Sendable [weak self] _, _ in
            Task { @MainActor in self?.rebuild() }
        })
        observations.append(unit.observe(\.allParameterValues, options: []) { @Sendable [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        })
    }

    isolated deinit {
        observations.forEach { $0.invalidate() }
        if let token { tree?.removeParameterObserver(token) }
    }

    // MARK: Reading

    public func parameter(_ address: AUParameterAddress) -> AudioUnitParameterDescription? {
        parameters.first { $0.address == address }
    }

    public func value(_ address: AUParameterAddress) -> AUValue {
        values[address] ?? host.parameter(address)?.value ?? 0
    }

    /// The plug-in's own formatting of a value ("-6.0", "Low Pass"), plus its unit when known.
    public func displayString(_ address: AUParameterAddress, value: AUValue? = nil) -> String {
        guard let parameter = host.parameter(address) else { return "" }
        var v = value ?? self.value(address)
        let text = parameter.string(fromValue: &v)
        let info = self.parameter(address)
        if let options = info?.valueStrings, info?.isIndexed == true {
            let index = Int(v.rounded() - (info?.minValue ?? 0))
            if options.indices.contains(index) { return options[index] }
        }
        let unitLabel = info?.unitName ?? info.map { $0.paramUnit.symbol } ?? ""
        return unitLabel.isEmpty ? text : "\(text) \(unitLabel)"
    }

    /// Parses user-typed text with the plug-in's parser; nil when it is not a valid value.
    public func parse(_ text: String, for address: AUParameterAddress) -> AUValue? {
        guard let parameter = host.parameter(address), let info = self.parameter(address) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let options = info.valueStrings, let index = options.firstIndex(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return info.minValue + AUValue(index)
        }
        let numeric = trimmed.split(separator: " ").first.map(String.init) ?? trimmed
        guard let parsed = AUValue(numeric) ?? Optional(parameter.value(from: trimmed)) else { return nil }
        return info.clamp(parsed)
    }

    // MARK: Writing

    /// Sets a value (clamped) on the unit. Ignored for read-only parameters.
    public func setValue(_ value: AUValue, for address: AUParameterAddress) {
        guard let info = parameter(address), info.isWritable, let parameter = host.parameter(address) else { return }
        let clamped = info.clamp(value)
        values[address] = clamped
        parameter.setValue(clamped, originator: token)
    }

    /// Restores every writable parameter to its instantiation-time value.
    public func resetToDefaults() {
        for info in parameters where info.isWritable { setValue(info.defaultValue, for: info.address) }
    }

    /// Re-reads all values from the unit (after preset or state changes).
    public func refresh() {
        var fresh = [AUParameterAddress: AUValue]()
        for parameter in tree?.allParameters ?? [] { fresh[parameter.address] = parameter.value }
        values = fresh
    }

    /// Current values as `EffectParameters` keyed by address (for macros and `setParameters`).
    public var effectParameters: EffectParameters {
        var p = EffectParameters()
        for (address, value) in values { p.set(String(address), Double(value)) }
        return p
    }

    /// Sonique `ParamSpec`s for every parameter (generic editor built from the built-in controls).
    public var specs: [ParamSpec] { parameters.map(\.spec) }

    // MARK: Tree

    private func rebuild() {
        if let token { tree?.removeParameterObserver(token) }
        token = nil
        tree = host.audioUnit.parameterTree
        guard let tree else {
            nodes = []
            parameters = []
            values = [:]
            return
        }
        var flat = [AudioUnitParameterDescription]()
        nodes = tree.children.compactMap { makeNode($0, path: [], into: &flat) }
        parameters = flat
        refresh()
        let inbox = self.inbox
        token = tree.token(byAddingParameterObserver: { @Sendable [weak self] address, value in
            guard inbox.post(address, value) else { return }
            Task { @MainActor in self?.drainInbox() }
        })
    }

    private func makeNode(_ node: AUParameterNode, path: [String], into flat: inout [AudioUnitParameterDescription]) -> Node? {
        if let parameter = node as? AUParameter {
            let info = AudioUnitParameterDescription(parameter, groupPath: path, defaultValue: host.defaultParameterValues[parameter.address])
            flat.append(info)
            return .parameter(info)
        }
        if let group = node as? AUParameterGroup {
            let childPath = path + [group.displayName]
            let children = group.children.compactMap { makeNode($0, path: childPath, into: &flat) }
            return .group(id: group.keyPath, name: group.displayName, children: children)
        }
        return nil
    }

    private func drainInbox() {
        for (address, value) in inbox.drain() { values[address] = value }
    }
}

/// Collects plug-in-side parameter changes from arbitrary threads for one main-actor flush.
private final class ParameterInbox: Sendable {
    private let pending = Mutex<(values: [AUParameterAddress: AUValue], scheduled: Bool)>(([:], false))

    /// Stores a change; returns true when the caller must schedule a drain.
    func post(_ address: AUParameterAddress, _ value: AUValue) -> Bool {
        pending.withLock { state in
            state.values[address] = value
            if state.scheduled { return false }
            state.scheduled = true
            return true
        }
    }

    func drain() -> [AUParameterAddress: AUValue] {
        pending.withLock { state in
            let values = state.values
            state = ([:], false)
            return values
        }
    }
}
