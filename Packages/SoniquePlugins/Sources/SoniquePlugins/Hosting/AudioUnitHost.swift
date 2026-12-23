import AudioToolbox
import AVFAudio
import Foundation
import SoniqueCore
import SoniqueDSP
import Synchronization

/// One instantiated Audio Unit: state, parameters, presets and crash (invalidation) detection.
///
/// Threading: the wrapped `AUAudioUnit` is used from one non-real-time thread at a time (the main
/// actor for UI, the engine's control thread for `AudioUnitProcessor.prepare`). Rendering goes
/// through `AudioUnitProcessor`, never through this class.
public final class AudioUnitHost: @unchecked Sendable {
    /// Posted (object: the host) when an out-of-process unit crashes or its connection drops.
    public static let didInvalidateNotification = Notification.Name("com.macloving.sonique.AudioUnitHost.didInvalidate")

    public let componentID: AudioUnitComponentID
    public let kind: AudioUnitKind
    /// The hosted unit. Do not call its render block directly; use `AudioUnitProcessor`.
    public let audioUnit: AUAudioUnit
    /// True when the unit runs in a separate process (crash isolated).
    public let isOutOfProcess: Bool
    /// Parameter values right after instantiation, before any state was applied (the unit's defaults).
    public let defaultParameterValues: [AUParameterAddress: AUValue]

    private let invalidated = Atomic<Bool>(false)
    private let handlers = Mutex<[@Sendable (AudioUnitHost) -> Void]>([])
    /// Written once in `init`, read in `deinit`.
    private var observerToken: (any NSObjectProtocol)?

    init(unit: AUAudioUnit, id: AudioUnitComponentID) {
        audioUnit = unit
        componentID = id
        kind = AudioUnitKind(componentType: id.type) ?? .effect
        isOutOfProcess = !unit.isLoadedInProcess
        var defaults = [AUParameterAddress: AUValue]()
        for parameter in unit.parameterTree?.allParameters ?? [] { defaults[parameter.address] = parameter.value }
        defaultParameterValues = defaults
        observerToken = NotificationCenter.default.addObserver(
            forName: Notification.Name(kAudioComponentInstanceInvalidationNotification as String), object: unit, queue: nil
        ) { [weak self] _ in
            self?.markInvalidated()
        }
    }

    deinit {
        if let observerToken { NotificationCenter.default.removeObserver(observerToken) }
    }

    // MARK: Loading

    /// Instantiates a component asynchronously (out of process by default).
    public static func load(_ id: AudioUnitComponentID, policy: AudioUnitLoadingPolicy = .outOfProcess, timeout: Duration = .seconds(10)) async throws(AudioUnitHostError) -> AudioUnitHost {
        try await AudioUnitLoader.load(id, policy: policy, timeout: timeout)
    }

    /// Instantiates the component a project references and restores its saved document state.
    public static func load(_ reference: AudioUnitReference, policy: AudioUnitLoadingPolicy = .outOfProcess, timeout: Duration = .seconds(10)) async throws(AudioUnitHostError) -> AudioUnitHost {
        let host = try await AudioUnitLoader.load(AudioUnitComponentID(reference), policy: policy, timeout: timeout)
        try host.restore(reference)
        return host
    }

    /// Blocking variant for synchronous call sites off the main thread.
    public static func loadBlocking(_ reference: AudioUnitReference, policy: AudioUnitLoadingPolicy = .outOfProcess, timeout: Duration = .seconds(10)) throws(AudioUnitHostError) -> AudioUnitHost {
        let host = try AudioUnitLoader.loadBlocking(AudioUnitComponentID(reference), policy: policy, timeout: timeout)
        try host.restore(reference)
        return host
    }

    // MARK: Identity

    public var name: String { audioUnit.audioUnitName ?? AudioUnitScanner.component(componentID)?.name ?? componentID.rawValue }
    public var manufacturerName: String { audioUnit.manufacturerName ?? AudioUnitScanner.component(componentID)?.manufacturerName ?? "" }

    /// A project reference carrying the current `fullStateForDocument`.
    public func makeReference() -> AudioUnitReference {
        AudioUnitReference(type: componentID.type, subtype: componentID.subtype, manufacturer: componentID.manufacturer, name: name, manufacturerName: manufacturerName, state: documentState())
    }

    // MARK: Crash detection

    /// True once the unit's process crashed or its connection was invalidated.
    public var isInvalidated: Bool { invalidated.load(ordering: .acquiring) }

    /// Registers a callback run (on an arbitrary thread) when the unit is invalidated.
    public func addInvalidationHandler(_ handler: @escaping @Sendable (AudioUnitHost) -> Void) {
        let fireNow = handlers.withLock { list -> Bool in
            list.append(handler)
            return isInvalidated
        }
        if fireNow { handler(self) }
    }

    /// Marks the unit dead, notifies handlers and posts `didInvalidateNotification`. Idempotent.
    func markInvalidated() {
        guard !invalidated.exchange(true, ordering: .acquiringAndReleasing) else { return }
        PluginsLog.hosting.error("Audio Unit \(self.componentID.rawValue, privacy: .public) was invalidated (plug-in crashed or disconnected)")
        for handler in handlers.withLock({ $0 }) { handler(self) }
        NotificationCenter.default.post(name: Self.didInvalidateNotification, object: self)
    }

    // MARK: Timing

    /// Processing latency the unit reports, seconds.
    public var latency: TimeInterval { audioUnit.latency }

    /// Ring-out after input stops, seconds (clamped to 60 s; some units report "infinite").
    public var tailTime: TimeInterval {
        let t = audioUnit.tailTime
        return t.isFinite ? min(max(t, 0), 60) : 60
    }

    // MARK: State

    /// The unit's `fullStateForDocument` as a binary property list (for `AudioUnitReference.state`).
    public func documentState() -> Data? {
        guard let state = audioUnit.fullStateForDocument else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
    }

    /// The unit's `fullState` as a binary property list.
    public func fullStateData() -> Data? {
        guard let state = audioUnit.fullState else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
    }

    /// Restores `fullStateForDocument` from `documentState()` data.
    public func restoreDocumentState(_ data: Data) throws(AudioUnitHostError) {
        audioUnit.fullStateForDocument = try Self.decodeState(data)
    }

    /// Restores `fullState` from `fullStateData()` data.
    public func restoreFullState(_ data: Data) throws(AudioUnitHostError) {
        audioUnit.fullState = try Self.decodeState(data)
    }

    /// Applies a reference's saved state (no-op without state).
    public func restore(_ reference: AudioUnitReference) throws(AudioUnitHostError) {
        guard let data = reference.state else { return }
        try restoreDocumentState(data)
    }

    static func decodeState(_ data: Data) throws(AudioUnitHostError) -> [String: Any] {
        let plist: Any
        do {
            plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw .invalidPreset(error.localizedDescription)
        }
        guard let dictionary = plist as? [String: Any] else { throw .invalidPreset("not a dictionary") }
        return dictionary
    }

    // MARK: Parameters

    /// The unit's parameter with this address.
    public func parameter(_ address: AUParameterAddress) -> AUParameter? {
        audioUnit.parameterTree?.parameter(withAddress: address)
    }

    /// Applies values keyed by parameter address (decimal string). Values are clamped to each
    /// parameter's range; unknown or read-only keys are ignored. Not for the audio thread.
    public func apply(_ parameters: EffectParameters) {
        guard let tree = audioUnit.parameterTree else { return }
        for (key, value) in parameters.values {
            guard let address = AUParameterAddress(key), let number = value.number,
                  let parameter = tree.parameter(withAddress: address), parameter.flags.contains(.flag_IsWritable) else { continue }
            let clamped = min(max(AUValue(number), parameter.minValue), parameter.maxValue)
            if parameter.value != clamped { parameter.setValue(clamped, originator: nil) }
        }
    }

    /// Every readable parameter's current value keyed by address (decimal string).
    public func currentParameters() -> EffectParameters {
        var result = EffectParameters()
        for parameter in audioUnit.parameterTree?.allParameters ?? [] where parameter.flags.contains(.flag_IsReadable) {
            result.set(String(parameter.address), Double(parameter.value))
        }
        return result
    }

    /// Restores every writable parameter to its instantiation-time value.
    public func resetParametersToDefaults() {
        var parameters = EffectParameters()
        for (address, value) in defaultParameterValues { parameters.set(String(address), Double(value)) }
        apply(parameters)
    }

    // MARK: Factory presets

    /// The unit's built-in presets.
    public var factoryPresets: [AudioUnitFactoryPreset] {
        (audioUnit.factoryPresets ?? []).map { AudioUnitFactoryPreset(number: $0.number, name: $0.name) }
    }

    /// Selects a factory preset by number; returns false when the unit has no such preset.
    @discardableResult
    public func selectFactoryPreset(number: Int) -> Bool {
        guard let preset = audioUnit.factoryPresets?.first(where: { $0.number == number }) else { return false }
        audioUnit.currentPreset = preset
        return true
    }

    /// Name of the preset last selected or loaded, if any.
    public var currentPresetName: String? { audioUnit.currentPreset?.name }
}

/// A unit's built-in preset (`AUAudioUnitPreset` with number ≥ 0).
public struct AudioUnitFactoryPreset: Identifiable, Hashable, Sendable {
    public var id: Int { number }
    public var number: Int
    public var name: String
}
