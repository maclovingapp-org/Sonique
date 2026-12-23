import AudioToolbox
import CoreAudio
import Foundation

/// Why the engine drives Core Audio through AUHAL rather than `AVAudioEngine`:
/// two independent AUHAL units (output and input) let the devices differ and let us own
/// the render callback outright — no engine graph, no Objective-C dispatch or locks on the
/// I/O thread — which is the only way to guarantee the no-allocation/no-lock contract.

private func makeHALUnit() throws -> AudioUnit {
    var desc = AudioComponentDescription(
        componentType: kAudioUnitType_Output,
        componentSubType: kAudioUnitSubType_HALOutput,
        componentManufacturer: kAudioUnitManufacturer_Apple,
        componentFlags: 0, componentFlagsMask: 0)
    guard let component = AudioComponentFindNext(nil, &desc) else {
        throw AudioHardwareError(operation: "Find the HAL output unit", status: -1)
    }
    var unit: AudioUnit?
    let status = AudioComponentInstanceNew(component, &unit)
    guard status == noErr, let unit else { throw AudioHardwareError(operation: "Create the HAL output unit", status: status) }
    return unit
}

private func check(_ status: OSStatus, _ operation: String) throws {
    if status != noErr { throw AudioHardwareError(operation: operation, status: status) }
}

private func setProperty<T>(_ unit: AudioUnit, _ id: AudioUnitPropertyID, _ scope: AudioUnitScope, _ element: AudioUnitElement, _ value: T, _ operation: String) throws {
    var v = value
    try check(withUnsafePointer(to: &v) { AudioUnitSetProperty(unit, id, scope, element, $0, UInt32(MemoryLayout<T>.size)) }, operation)
}

/// Float32 non-interleaved client format.
func planarFloatFormat(sampleRate: Double, channels: Int) -> AudioStreamBasicDescription {
    AudioStreamBasicDescription(
        mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
        mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
        mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
}

/// Render-callback context: the engine core plus a preallocated channel-pointer table.
final class OutputContext: @unchecked Sendable {
    let core: EngineCore
    let table = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: 32)
    init(core: EngineCore) { self.core = core }
    deinit { table.deallocate() }

    @inline(__always) func render(_ ioData: UnsafeMutablePointer<AudioBufferList>, frames: Int, hostTime: UInt64) {
        let list = UnsafeMutableAudioBufferListPointer(ioData)
        var channels = 0
        for i in RTRange(0, min(list.count, 32)) {
            guard let data = list[i].mData else { continue }
            table[channels] = data.assumingMemoryBound(to: Float.self)
            channels += 1
        }
        core.renderOutput(UnsafePointer(table), channelCount: channels, frames: frames, hostTime: hostTime)
    }
}

private func outputRenderCallback(
    _ refCon: UnsafeMutableRawPointer,
    _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
    _ timeStamp: UnsafePointer<AudioTimeStamp>,
    _ bus: UInt32,
    _ frames: UInt32,
    _ ioData: UnsafeMutablePointer<AudioBufferList>?
) -> OSStatus {
    guard let ioData else { return noErr }
    let ts = timeStamp.pointee
    let host = ts.mFlags.contains(.hostTimeValid) ? ts.mHostTime : 0
    Unmanaged<OutputContext>.fromOpaque(refCon)._withUnsafeGuaranteedRef { $0.render(ioData, frames: Int(frames), hostTime: host) }
    return noErr
}

private func inputCallback(
    _ refCon: UnsafeMutableRawPointer,
    _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
    _ timeStamp: UnsafePointer<AudioTimeStamp>,
    _ bus: UInt32,
    _ frames: UInt32,
    _ ioData: UnsafeMutablePointer<AudioBufferList>?
) -> OSStatus {
    Unmanaged<InputCore>.fromOpaque(refCon)._withUnsafeGuaranteedRef { $0.renderInput(flags: flags, timeStamp: timeStamp, bus: bus, frames: frames) }
}

/// AUHAL output unit rendering `EngineCore` at the project rate (AUHAL converts to the
/// device's rate when they differ).
final class OutputUnit {
    let device: AudioObjectID
    let channelCount: Int
    private let unit: AudioUnit
    private let context: OutputContext
    private(set) var isRunning = false

    init(device: AudioObjectID, core: EngineCore) throws {
        self.device = device
        unit = try makeHALUnit()
        context = OutputContext(core: core)
        let deviceChannels = AudioHardware.channelCount(device, scope: .output)
        guard deviceChannels > 0 else {
            AudioComponentInstanceDispose(unit)
            throw AudioHardwareError(operation: "Open output device (no output channels)", status: -1)
        }
        channelCount = min(deviceChannels, 2)
        do {
            try setProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, device, "Select output device")
            try setProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, planarFloatFormat(sampleRate: core.sampleRate, channels: channelCount), "Set output format")
            try setProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, UInt32(core.maxFrames), "Set maximum frames")
            let callback = AURenderCallbackStruct(inputProc: outputRenderCallback, inputProcRefCon: Unmanaged.passUnretained(context).toOpaque())
            try setProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, callback, "Install render callback")
            try check(AudioUnitInitialize(unit), "Initialize output unit")
        } catch {
            AudioComponentInstanceDispose(unit)
            throw error
        }
    }

    deinit {
        if isRunning { AudioOutputUnitStop(unit) }
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }

    func start() throws {
        guard !isRunning else { return }
        try check(AudioOutputUnitStart(unit), "Start output")
        isRunning = true
    }

    /// Stops the unit; returns after the last render callback has finished.
    func stop() {
        guard isRunning else { return }
        AudioOutputUnitStop(unit)
        isRunning = false
    }
}

/// AUHAL input unit feeding `InputCore` at the device's input rate.
final class InputUnit {
    let device: AudioObjectID
    let core: InputCore
    let sampleRate: Double
    private let unit: AudioUnit
    private(set) var isRunning = false

    /// Opens `device` for input. Only call after microphone permission is granted.
    init(device: AudioObjectID, capture: CaptureControl) throws {
        self.device = device
        let u = try makeHALUnit()
        unit = u
        do {
            try setProperty(u, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(1), "Enable input")
            try setProperty(u, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0), "Disable output")
            try setProperty(u, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, device, "Select input device")
            var hw = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check(AudioUnitGetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hw, &size), "Read input format")
            let rate = hw.mSampleRate > 0 ? hw.mSampleRate : (AudioHardware.get(device, kAudioDevicePropertyNominalSampleRate, initial: Float64(48_000)) ?? 48_000)
            let channels = max(1, min(Int(hw.mChannelsPerFrame), 32))
            sampleRate = rate
            core = InputCore(channels: channels, sampleRate: rate, capture: capture)
            try setProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, planarFloatFormat(sampleRate: rate, channels: channels), "Set input format")
            try setProperty(u, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, UInt32(core.maxFrames), "Set maximum frames")
            let callback = AURenderCallbackStruct(inputProc: inputCallback, inputProcRefCon: Unmanaged.passUnretained(core).toOpaque())
            try setProperty(u, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, callback, "Install input callback")
            try check(AudioUnitInitialize(u), "Initialize input unit")
            core.unit = u
        } catch {
            AudioComponentInstanceDispose(u)
            throw error
        }
    }

    deinit {
        if isRunning { AudioOutputUnitStop(unit) }
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }

    func start() throws {
        guard !isRunning else { return }
        try check(AudioOutputUnitStart(unit), "Start input")
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        AudioOutputUnitStop(unit)
        isRunning = false
    }
}
