import CoreAudio
import Foundation

/// Input or output side of a device.
public enum AudioScope: String, Sendable, Hashable, CaseIterable {
    case input, output

    var halScope: AudioObjectPropertyScope {
        self == .input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput
    }
}

/// How a device is connected.
public enum AudioTransportKind: String, Sendable, Hashable {
    case builtIn, usb, bluetooth, thunderbolt, firewire, pci, hdmi, displayPort, airPlay, aggregate, virtual, unknown
}

/// A Core Audio device as shown in Audio Setup.
public struct AudioDeviceInfo: Identifiable, Sendable, Hashable {
    public var id: AudioObjectID
    /// Persistent identifier (survives reboots and reconnection); store this in settings.
    public var uid: String
    public var name: String
    public var manufacturer: String
    public var inputChannels: Int
    public var outputChannels: Int
    public var nominalSampleRate: Double
    /// Sample rates the device supports (discrete values from its ranges).
    public var availableSampleRates: [Double]
    public var bufferFrameRange: ClosedRange<Int>
    public var bufferFrames: Int
    public var transport: AudioTransportKind
    public var isDefaultInput: Bool
    public var isDefaultOutput: Bool

    public var hasInput: Bool { inputChannels > 0 }
    public var hasOutput: Bool { outputChannels > 0 }
}

/// Reported latency of one side of a device, in frames at `sampleRate`.
public struct DeviceLatency: Sendable, Hashable {
    public var deviceFrames: Int
    public var safetyOffsetFrames: Int
    public var streamFrames: Int
    public var bufferFrames: Int
    public var sampleRate: Double

    /// Latency of the converters and hardware (what recording compensation removes).
    public var hardwareSeconds: Double { Double(deviceFrames + safetyOffsetFrames + streamFrames) / max(sampleRate, 1) }
    /// Device + stream + safety offset + one I/O buffer (what the user hears).
    public var totalSeconds: Double { Double(deviceFrames + safetyOffsetFrames + streamFrames + bufferFrames) / max(sampleRate, 1) }

    public init(deviceFrames: Int, safetyOffsetFrames: Int, streamFrames: Int, bufferFrames: Int, sampleRate: Double) {
        self.deviceFrames = deviceFrames
        self.safetyOffsetFrames = safetyOffsetFrames
        self.streamFrames = streamFrames
        self.bufferFrames = bufferFrames
        self.sampleRate = sampleRate
    }
}

/// Errors from device configuration.
public struct AudioHardwareError: Error, LocalizedError, Hashable {
    public var operation: String
    public var status: OSStatus
    public var errorDescription: String? { "\(operation) failed (Core Audio error \(status))." }
}

/// Thin, typed wrappers over the Core Audio HAL property API.
public enum AudioHardware {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, initial: T) -> T? {
        var addr = address(selector, scope)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }

    static func set<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, value: T, operation: String) throws {
        var addr = address(selector, scope)
        var v = value
        let status = withUnsafePointer(to: &v) { AudioObjectSetPropertyData(object, &addr, 0, nil, UInt32(MemoryLayout<T>.size), $0) }
        if status != noErr { throw AudioHardwareError(operation: operation, status: status) }
    }

    static func getArray<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, of: T.Type) -> [T] {
        var addr = address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: max(MemoryLayout<T>.alignment, 8))
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, raw) == noErr else { return [] }
        let typed = raw.bindMemory(to: T.self, capacity: count)
        return Array(UnsafeBufferPointer(start: typed, count: count))
    }

    static func getString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0) }
        guard status == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    /// Number of channels a device exposes in `scope`.
    public static func channelCount(_ device: AudioObjectID, scope: AudioScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope.halScope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Every device currently known to the system.
    public static func devices() -> [AudioDeviceInfo] {
        let ids = getArray(system, kAudioHardwarePropertyDevices, of: AudioObjectID.self)
        let defIn = defaultDevice(.input)
        let defOut = defaultDevice(.output)
        return ids.compactMap { info(for: $0, defaultInput: defIn, defaultOutput: defOut) }
    }

    static func info(for id: AudioObjectID, defaultInput: AudioObjectID?, defaultOutput: AudioObjectID?) -> AudioDeviceInfo? {
        guard let uid = getString(id, kAudioDevicePropertyDeviceUID) else { return nil }
        let ranges = getArray(id, kAudioDevicePropertyAvailableNominalSampleRates, of: AudioValueRange.self)
        let common: [Double] = [8_000, 11_025, 16_000, 22_050, 32_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000]
        var rates = Set<Double>()
        for r in ranges {
            if r.mMinimum == r.mMaximum { rates.insert(r.mMinimum) } else { for c in common where c >= r.mMinimum && c <= r.mMaximum { rates.insert(c) } }
        }
        let bufferRange = get(id, kAudioDevicePropertyBufferFrameSizeRange, initial: AudioValueRange(mMinimum: 32, mMaximum: 4_096))
            ?? AudioValueRange(mMinimum: 32, mMaximum: 4_096)
        let lo = max(Int(bufferRange.mMinimum), 1)
        return AudioDeviceInfo(
            id: id, uid: uid,
            name: getString(id, kAudioObjectPropertyName) ?? "Audio Device",
            manufacturer: getString(id, kAudioObjectPropertyManufacturer) ?? "",
            inputChannels: channelCount(id, scope: .input),
            outputChannels: channelCount(id, scope: .output),
            nominalSampleRate: get(id, kAudioDevicePropertyNominalSampleRate, initial: Float64(0)) ?? 0,
            availableSampleRates: rates.sorted(),
            bufferFrameRange: lo...max(Int(bufferRange.mMaximum), lo),
            bufferFrames: Int(get(id, kAudioDevicePropertyBufferFrameSize, initial: UInt32(0)) ?? 0),
            transport: transportKind(id),
            isDefaultInput: id == defaultInput,
            isDefaultOutput: id == defaultOutput)
    }

    static func transportKind(_ id: AudioObjectID) -> AudioTransportKind {
        let t = get(id, kAudioDevicePropertyTransportType, initial: UInt32(0)) ?? 0
        switch t {
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeUSB: return .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeThunderbolt: return .thunderbolt
        case kAudioDeviceTransportTypeFireWire: return .firewire
        case kAudioDeviceTransportTypePCI: return .pci
        case kAudioDeviceTransportTypeHDMI: return .hdmi
        case kAudioDeviceTransportTypeDisplayPort: return .displayPort
        case kAudioDeviceTransportTypeAirPlay: return .airPlay
        case kAudioDeviceTransportTypeAggregate: return .aggregate
        case kAudioDeviceTransportTypeVirtual: return .virtual
        default: return .unknown
        }
    }

    /// The system default device for `scope`.
    public static func defaultDevice(_ scope: AudioScope) -> AudioObjectID? {
        let sel = scope == .input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        guard let id = get(system, sel, initial: AudioObjectID(kAudioObjectUnknown)), id != kAudioObjectUnknown else { return nil }
        return id
    }

    /// Resolves a persistent UID to the current device ID.
    public static func device(uid: String) -> AudioObjectID? {
        getArray(system, kAudioHardwarePropertyDevices, of: AudioObjectID.self).first { getString($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    public static func isAlive(_ device: AudioObjectID) -> Bool {
        (get(device, kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0)) ?? 0) != 0
    }

    /// Reported latency for one side of a device at its current buffer size.
    public static func latency(_ device: AudioObjectID, scope: AudioScope) -> DeviceLatency {
        let s = scope.halScope
        let deviceFrames = Int(get(device, kAudioDevicePropertyLatency, s, initial: UInt32(0)) ?? 0)
        let safety = Int(get(device, kAudioDevicePropertySafetyOffset, s, initial: UInt32(0)) ?? 0)
        let streams = getArray(device, kAudioDevicePropertyStreams, s, of: AudioStreamID.self)
        let stream = streams.first.flatMap { get($0, kAudioStreamPropertyLatency, initial: UInt32(0)) } ?? 0
        let buffer = Int(get(device, kAudioDevicePropertyBufferFrameSize, initial: UInt32(0)) ?? 0)
        let rate = get(device, kAudioDevicePropertyNominalSampleRate, initial: Float64(0)) ?? 0
        return DeviceLatency(deviceFrames: deviceFrames, safetyOffsetFrames: safety, streamFrames: Int(stream), bufferFrames: buffer, sampleRate: rate)
    }

    public static func setSampleRate(_ rate: Double, device: AudioObjectID) throws {
        try set(device, kAudioDevicePropertyNominalSampleRate, value: Float64(rate), operation: "Set sample rate")
    }

    /// Sets the I/O buffer size (clamped to 32…4096 and the device's range).
    public static func setBufferFrames(_ frames: Int, device: AudioObjectID) throws {
        let clamped = UInt32(min(max(frames, 32), 4_096))
        try set(device, kAudioDevicePropertyBufferFrameSize, value: clamped, operation: "Set buffer size")
    }

    /// Takes or releases exclusive ("hog") access to a device.
    public static func setHogMode(_ exclusive: Bool, device: AudioObjectID) throws {
        let owner = get(device, kAudioDevicePropertyHogMode, initial: pid_t(-1)) ?? -1
        let mine = getpid()
        if exclusive, owner == mine { return }
        if !exclusive, owner != mine { return }
        try set(device, kAudioDevicePropertyHogMode, value: exclusive ? mine : pid_t(-1), operation: exclusive ? "Take exclusive access" : "Release exclusive access")
    }

    public static func isHogged(byThisProcess device: AudioObjectID) -> Bool {
        (get(device, kAudioDevicePropertyHogMode, initial: pid_t(-1)) ?? -1) == getpid()
    }
}

/// Calls back (on the main actor) when devices appear/disappear, defaults change, or a
/// watched device dies. Listener blocks run on a private queue and hop to the main actor.
final class HardwareListener: @unchecked Sendable {
    enum Event: Sendable {
        case devicesChanged
        case defaultChanged(AudioScope)
        case deviceDied(AudioObjectID)
    }

    private let queue = DispatchQueue(label: "com.macloving.sonique.hal-listener")
    private var registrations: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private let handler: @Sendable (Event) -> Void

    init(handler: @escaping @Sendable (Event) -> Void) {
        self.handler = handler
        add(AudioHardware.system, kAudioHardwarePropertyDevices, .devicesChanged)
        add(AudioHardware.system, kAudioHardwarePropertyDefaultInputDevice, .defaultChanged(.input))
        add(AudioHardware.system, kAudioHardwarePropertyDefaultOutputDevice, .defaultChanged(.output))
    }

    deinit {
        for (object, address, block) in registrations {
            var a = address
            AudioObjectRemovePropertyListenerBlock(object, &a, queue, block)
        }
    }

    /// Watches a device's "is alive" flag (called when devices are (re)selected).
    func watch(_ device: AudioObjectID) {
        guard !registrations.contains(where: { $0.0 == device }) else { return }
        add(device, kAudioDevicePropertyDeviceIsAlive, .deviceDied(device))
    }

    private func add(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ event: Event) {
        var address = AudioHardware.address(selector)
        let handler = self.handler
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler(event) }
        if AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr {
            registrations.append((object, address, block))
        }
    }
}
