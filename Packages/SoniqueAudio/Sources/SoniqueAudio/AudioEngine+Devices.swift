import CoreAudio
import Foundation

/// Audio Setup: device lists, selection, rates, buffer sizes, latency, hot-plug.
extension AudioEngine {
    /// Re-enumerates devices and updates the current selections and latencies.
    public func refreshDevices() {
        let all = AudioHardware.devices()
        outputDevices = all.filter(\.hasOutput)
        inputDevices = all.filter(\.hasInput)
        let out = output?.device ?? resolvedDevice(.output)
        currentOutputDevice = out.flatMap { id in outputDevices.first { $0.id == id } }
        let inp = input?.device ?? resolvedDevice(.input)
        currentInputDevice = inp.flatMap { id in inputDevices.first { $0.id == id } }
        outputLatency = out.map { AudioHardware.latency($0, scope: .output) }
        inputLatency = inp.map { AudioHardware.latency($0, scope: .input) }
        microphoneAccess = MicrophonePermission.status
    }

    /// Selects an output device by UID (nil = follow the system default).
    public func selectOutputDevice(uid: String?) { settings.outputDeviceUID = uid }

    /// Selects an input device by UID (nil = follow the system default).
    public func selectInputDevice(uid: String?) { settings.inputDeviceUID = uid }

    /// Sets the devices' nominal sample rate (nil leaves the device alone).
    public func setDeviceSampleRate(_ rate: Double?) { settings.deviceSampleRate = rate }

    /// Sets the I/O buffer size (32…4096 frames).
    public func setBufferSize(_ frames: Int) { settings.bufferFrames = min(max(frames, 32), 4_096) }

    /// Sets the user latency offset (ms) for a device, added to recording compensation.
    public func setLatencyOffset(milliseconds: Double, forDevice uid: String) {
        settings.latencyOffsetsMs[uid] = milliseconds
    }

    /// Whether recording is possible, and if not, a sentence explaining why (record safety).
    public var recordingUnavailableReason: String? {
        if inputDevices.isEmpty && resolvedDevice(.input) == nil { return RecordingError.noInputDevice.errorDescription }
        if microphoneAccess == .denied || microphoneAccess == .restricted { return RecordingError.microphoneDenied.errorDescription }
        return nil
    }

    /// Seconds recorded audio is shifted to compensate round-trip latency with the current
    /// devices (measured value when available, else reported hardware latency, plus offsets).
    public var recordingLatencyCompensation: Double {
        let key = EngineSettings.roundTripKey(output: currentOutputDevice?.uid, input: currentInputDevice?.uid)
        let measured = settings.measuredRoundTripMs[key].map { $0 / 1_000 }
        let offset = currentInputDevice.flatMap { settings.latencyOffsetsMs[$0.uid] } ?? 0
        let plugin = snapshots.currentSnapshot?.totalLatency ?? 0
        return LatencyCompensation.shift(
            outputHardware: outputLatency?.hardwareSeconds ?? 0, inputHardware: inputLatency?.hardwareSeconds ?? 0,
            measuredRoundTrip: measured, userOffsetMs: offset, pluginLatencyFrames: plugin, sampleRate: core.sampleRate)
    }

    func resolvedDevice(_ scope: AudioScope) -> AudioObjectID? {
        let uid = scope == .output ? settings.outputDeviceUID : settings.inputDeviceUID
        if let uid, let id = AudioHardware.device(uid: uid), AudioHardware.isAlive(id) { return id }
        return AudioHardware.defaultDevice(scope)
    }

    // MARK: Output

    /// Opens and starts the output unit if needed.
    func ensureOutput() {
        if output == nil {
            guard let device = resolvedDevice(.output) else {
                notice = .deviceError(RecordingError.noOutputDevice.errorDescription ?? "")
                return
            }
            configure(device)
            if settings.exclusiveMode {
                do {
                    try AudioHardware.setHogMode(true, device: device)
                    hoggedDevice = device
                } catch {
                    notice = .deviceError(error.localizedDescription)
                }
            }
            do {
                output = try OutputUnit(device: device, core: core)
            } catch {
                notice = .deviceError(error.localizedDescription)
                AudioEngine.log.error("Output open failed: \(error.localizedDescription, privacy: .public)")
                return
            }
            listener?.watch(device)
            refreshDevices()
        }
        guard let output, !output.isRunning else { return }
        do {
            try output.start()
            core.meteringEnabled.store(true)
            analyzer.start()
        } catch {
            notice = .deviceError(error.localizedDescription)
        }
    }

    func reopenOutput() {
        let wasRunning = output?.isRunning ?? false
        output?.stop()
        output = nil
        releaseHogIfNeeded()
        if wasRunning { ensureOutput() } else { refreshDevices() }
    }

    func releaseHogIfNeeded() {
        guard let device = hoggedDevice else { return }
        try? AudioHardware.setHogMode(false, device: device)
        hoggedDevice = nil
    }

    /// Applies the requested sample rate and buffer size to a device.
    func configure(_ device: AudioObjectID) {
        if let rate = settings.deviceSampleRate {
            do { try AudioHardware.setSampleRate(rate, device: device) } catch { notice = .deviceError(error.localizedDescription) }
        }
        do { try AudioHardware.setBufferFrames(settings.bufferFrames, device: device) } catch {
            AudioEngine.log.error("Buffer size not applied: \(error.localizedDescription, privacy: .public)")
        }
    }

    func configureDevices() {
        if let d = output?.device { configure(d) }
        if let d = input?.device, d != output?.device { configure(d) }
        refreshDevices()
    }

    // MARK: Input

    /// Opens the input device. Callers must have microphone permission.
    @discardableResult
    func openInput() throws -> InputUnit {
        if let input { return input }
        guard MicrophonePermission.status == .authorized else { throw RecordingError.microphoneDenied }
        guard let device = resolvedDevice(.input) else { throw RecordingError.noInputDevice }
        if device != output?.device { configure(device) }
        let unit: InputUnit
        do {
            unit = try InputUnit(device: device, capture: capture)
            try unit.start()
        } catch let e as RecordingError {
            throw e
        } catch {
            throw RecordingError.deviceFailure(error.localizedDescription)
        }
        input = unit
        let b = InputBridge(ring: unit.core.monitorRing, channels: unit.core.channelCount, inputRate: unit.sampleRate, outputRate: core.sampleRate, inputBufferFrames: settings.bufferFrames)
        bridge = b
        core.inputs.publish(b, view: Unmanaged.passUnretained(b).toOpaque())
        isInputOpen = true
        listener?.watch(device)
        refreshDevices()
        return unit
    }

    func closeInput() {
        guard let input else { return }
        input.stop()
        core.inputs.publish(nil, view: nil)
        bridge = nil
        self.input = nil
        isInputOpen = false
    }

    func reopenInput() {
        guard input != nil else {
            refreshDevices()
            return
        }
        let recordingSession = session
        let lostAt = HostClock.now()
        closeInput()
        do {
            let unit = try openInput()
            unit.core.monitorEnabled.store(monitoringWanted)
            let gap = HostClock.seconds(HostClock.now() - lostAt)
            recordingSession?.writer.switchSource(CaptureSource(unit.core), gap: gap)
        } catch {
            notice = .deviceError(error.localizedDescription)
        }
    }

    // MARK: Hot-plug

    func handleHardware(_ event: HardwareListener.Event) {
        switch event {
        case .devicesChanged:
            refreshDevices()
            emit(.devicesChanged)
            if let d = output?.device, !AudioHardware.isAlive(d) { outputLost(d) }
            if let d = input?.device, !AudioHardware.isAlive(d) { inputLost(d) }
        case .defaultChanged(.output):
            if settings.outputDeviceUID == nil, output?.device != AudioHardware.defaultDevice(.output) { reopenOutput() }
            refreshDevices()
        case .defaultChanged(.input):
            if settings.inputDeviceUID == nil, input != nil, input?.device != AudioHardware.defaultDevice(.input) { reopenInput() }
            refreshDevices()
        case let .deviceDied(id):
            guard !AudioHardware.isAlive(id) else { return }
            if id == output?.device { outputLost(id) }
            if id == input?.device { inputLost(id) }
        }
    }

    private func outputLost(_ device: AudioObjectID) {
        let name = currentOutputDevice?.name ?? "Output device"
        output?.stop()
        output = nil
        hoggedDevice = nil
        let fallback = AudioHardware.defaultDevice(.output).flatMap { id in AudioHardware.devices().first { $0.id == id }?.name }
        let n = EngineNotice.outputDeviceLost(name: name, fallback: fallback)
        notice = n
        emit(.notice(n))
        updateIdle()
        refreshDevices()
    }

    private func inputLost(_ device: AudioObjectID) {
        let name = currentInputDevice?.name ?? "Input device"
        let recordingSession = session
        let lastCallback = input?.core.lastCallbackHost.load(ordering: .relaxed) ?? HostClock.now()
        closeInput()
        var fallbackName: String?
        if recordingSession != nil || monitoringWanted {
            do {
                let unit = try openInput()
                unit.core.monitorEnabled.store(monitoringWanted)
                fallbackName = currentInputDevice?.name
                let gap = HostClock.seconds(HostClock.now() - min(lastCallback, HostClock.now()))
                recordingSession?.writer.switchSource(CaptureSource(unit.core), gap: gap)
            } catch {
                AudioEngine.log.error("No fallback input: \(error.localizedDescription, privacy: .public)")
            }
        }
        let n = EngineNotice.inputDeviceLost(name: name, fallback: fallbackName, whileRecording: recordingSession != nil)
        notice = n
        emit(.notice(n))
        if recordingSession != nil && input == nil { _ = stopRecording() }
        refreshDevices()
    }
}
