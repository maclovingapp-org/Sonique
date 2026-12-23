import SoniqueAudio
import SwiftUI

/// Devices, channels, buffer and latency as Noir sections: used by Settings › Audio and the title bar's
/// input popover. Changes apply to the running engine at once and are saved.
struct AudioSetupForm: View {
    let engine: AudioEngine
    @Bindable var settings: AppSettings
    var compact = false
    /// A live input level row (Audio Setup's popover).
    var inputLevel: AnyView?
    var onMeasureLatency: (() -> Void)?
    @State private var showLatency = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            NoirSection("Output") {
                DevicePicker(title: "Device", devices: engine.outputDevices, isOutput: true,
                             followsSystem: settings.prefs.audio.followSystemOutput, uid: engine.currentOutputDevice?.uid) { uid in
                    settings.prefs.audio.followSystemOutput = uid == nil
                    if let uid { settings.prefs.audio.outputDeviceUID = uid }
                    engine.selectOutputDevice(uid: uid)
                }
            }
            NoirSection("Input") {
                DevicePicker(title: "Device", devices: engine.inputDevices, isOutput: false,
                             followsSystem: settings.prefs.audio.followSystemInput, uid: engine.currentInputDevice?.uid) { uid in
                    settings.prefs.audio.followSystemInput = uid == nil
                    if let uid { settings.prefs.audio.inputDeviceUID = uid }
                    engine.selectInputDevice(uid: uid)
                }
                if let level = inputLevel { level }
                NoirPicker("New track channels", selection: Binding(get: {
                    DocumentModel.recordingChannelCount(preferred: settings.prefs.audio.inputChannelCount,
                                                       available: engine.currentInputDevice?.inputChannels)
                }, set: { settings.prefs.audio.inputChannelCount = $0 })) {
                    ForEach(1...DocumentModel.recordingChannelCount(preferred: 2, available: engine.currentInputDevice?.inputChannels), id: \.self) { n in
                        Text(n == 1 ? "Mono" : (n == 2 ? "Stereo" : "\(n) channels")).tag(n)
                    }
                }
                NoirNote("Existing tracks keep their own input channels.")
                if engine.currentInputDevice?.inputChannels == 1 {
                    NoirNote("This microphone records in mono. Stereo tracks keep their existing input routing.")
                }
            }
            if compact {
                NoirDisclosure("Advanced audio settings", isExpanded: $showLatency) { latencySection }
            } else { latencySection }
        }
        .onAppear { engine.refreshDevices() }
    }
    private var latencySection: some View {
        NoirSection("Latency", footer: compact ? nil : "Smaller buffers lower the delay you hear while monitoring, but use more of your Mac's power.") {
            if let dev = engine.currentOutputDevice, !dev.availableSampleRates.isEmpty {
                NoirPicker("Device sample rate", selection: Binding(get: { engine.settings.deviceSampleRate ?? 0 }, set: { r in engine.setDeviceSampleRate(r == 0 ? nil : r) })) {
                    Text("Automatic").tag(0.0)
                    ForEach(dev.availableSampleRates, id: \.self) { Text(ProjectRates.label($0)).tag($0) }
                }
            }
            NoirPicker("Buffer size", selection: Binding(get: { settings.prefs.audio.bufferSize }, set: { n in
                settings.prefs.audio.bufferSize = n
                engine.setBufferSize(n)
            })) {
                ForEach([32, 64, 128, 256, 512, 1024, 2048, 4096], id: \.self) { Text("\($0) samples").tag($0) }
            }
            if let o = engine.outputLatency {
                NoirRow("Output latency") { Text(String(format: "%.1f ms", o.totalSeconds * 1000)).font(Noir.label(12)).foregroundStyle(Noir.ink2) }
            }
            if let i = engine.inputLatency {
                NoirRow("Input latency") { Text(String(format: "%.1f ms", i.totalSeconds * 1000)).font(Noir.label(12)).foregroundStyle(Noir.ink2) }
            }
            if let uid = engine.currentInputDevice?.uid {
                NoirRow("Latency correction", detail: "Lines recordings up with what you hear") {
                    HStack(spacing: 6) {
                        NoirNumberField("Latency correction", value: Binding(get: { settings.prefs.audio.latencyOffsets[uid] ?? 0 }, set: { v in
                            settings.prefs.audio.latencyOffsets[uid] = v
                            engine.setLatencyOffset(milliseconds: v, forDevice: uid)
                        }), in: -500...500, step: 1, unit: "ms", fractionDigits: 1)
                        if let onMeasureLatency { Button("Measure", action: onMeasureLatency).buttonStyle(.noirCompact) }
                    }
                }
            }
        }
    }

}

/// One device pop-up per direction (S-30): the first item follows the system and names the device it is
/// using now ("System Default (MacBook Pro Speakers)"); the list refreshes when the form appears.
struct DevicePicker: View {
    let title: LocalizedStringKey
    let devices: [AudioDeviceInfo]
    let isOutput: Bool
    let followsSystem: Bool
    let uid: String?
    let choose: (String?) -> Void

    static func systemDefaultTitle(_ devices: [AudioDeviceInfo], output: Bool) -> String {
        let d = devices.first { output ? $0.isDefaultOutput : $0.isDefaultInput }
        return d.map { "System Default (\($0.name))" } ?? "System Default"
    }

    var body: some View {
        NoirPicker(isOutput ? "Output device" : "Input device", selection: Binding(get: { followsSystem ? "" : (uid ?? "") }, set: { choose($0.isEmpty ? nil : $0) })) {
            Text(Self.systemDefaultTitle(devices, output: isOutput)).tag("")
            ForEach(devices) { d in Text(d.name).tag(d.uid) }
        }
        .disabled(devices.isEmpty)
    }
}

/// The title bar's input popover (§1.10): recording destination, the input with its live level, then the
/// same device choices. Opened by New Recording it ends with one Start Recording key (Return), or the reason
/// recording can't start.
struct AudioSetupPopover: View {
    @Bindable var model: DocumentModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Audio Setup").font(Noir.sheetTitleFont).foregroundStyle(Noir.ink)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            Rectangle().fill(Noir.line).frame(height: 1)
            ScrollHeightCap(max: 520) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let reason = model.recordDisabledReason {
                            NoirSection("Recording unavailable") {
                                NoirNote(verbatim: reason)
                                if model.engine.microphoneAccess == .denied || model.engine.microphoneAccess == .restricted {
                                    Button("Open Microphone Settings") { model.openMicrophoneSettings() }.buttonStyle(.noir)
                                }
                            }
                        }
                        NoirSection("Recording", footer: "Stop finishes and keeps the take.") {
                            NoirNote(verbatim: "Records to: " + (model.recordTargetName ?? "a new track"))
                            Toggle("Play other tracks while recording", isOn: Bindable(model.settings).prefs.recording.overdub)
                            Toggle("Count in before recording", isOn: Bindable(model.settings).prefs.recording.countdown)
                        }
                        AudioSetupForm(engine: model.engine, settings: model.settings, compact: true, inputLevel: AnyView(levelRow)) { model.sheet = .latency }
                    }.padding(16)
                }
            }
            if model.audioSetupOffersRecord {
                Rectangle().fill(Noir.line).frame(height: 1)
                HStack {
                    Spacer()
                    Button("Start Recording") { model.startRecordingFromSetup() }
                        .buttonStyle(.noirPrimary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.recordDisabledReason != nil)
                }
                .padding(12)
            }
        }
        .frame(width: 400)
        .background(Noir.sheet)
        .noirScreen()
        .onAppear { if model.engineStarted { model.engine.setInputLevelCheck(true) } }
        .onDisappear {
            if model.engineStarted { model.engine.setInputLevelCheck(false) }
        }
    }

    /// The input's level, live while the popover shows, so a silent microphone is found before recording.
    private var levelRow: some View {
        NoirRow("Level") {
            LevelMeterView(isActive: true, vertical: false, style: model.settings.prefs.interface.meterStyle,
                           label: "Input level",
                           read: { [weak model] in model?.meterSource?.recordingLevels ?? .silent })
                .frame(width: 170, height: 12)
        }
    }
}
