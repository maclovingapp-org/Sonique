import AppKit
import SoniqueAudio
import SoniqueCore
import SwiftUI

// MARK: Audio

/// The microphone, the devices and channels; buffer size, device rate and latency under Advanced (A-13).
struct AudioPane: View {
    @Bindable var settings: AppSettings

    var body: some View {
        MicrophoneSection()
        if let doc = AppController.shared.currentDocument {
            AudioSetupForm(engine: doc.engine, settings: settings, compact: true) { doc.sheet = .latency }
        } else {
            OfflineAudioSetupForm(settings: settings)
        }
    }
}

// MARK: Recording

/// Every recording option in one place (A-08), with the same words as Audio Setup and the Playback menu.
struct RecordingPane: View {
    @Bindable var settings: AppSettings
    private var r: Binding<Preferences.Recording> { $settings.prefs.recording }

    enum Naming: Hashable { case number, dateTime, custom }

    private var naming: Binding<Naming> {
        Binding(get: {
            if settings.prefs.recording.nameTracksWithDateTime { return .dateTime }
            return settings.prefs.recording.customTrackName.isEmpty ? .number : .custom
        }, set: { n in
            settings.prefs.recording.nameTracksWithDateTime = n == .dateTime
            if n == .custom && settings.prefs.recording.customTrackName.isEmpty { settings.prefs.recording.customTrackName = "Take" }
            if n != .custom { settings.prefs.recording.customTrackName = "" }
        })
    }

    var body: some View {
        NoirSection("While recording") {
            Toggle("Play other tracks while recording", isOn: r.overdub)
            Toggle("Count in before recording", isOn: r.countdown)
            Toggle("Click while recording", isOn: r.metronome)
            Toggle("Hear the input while recording", isOn: r.softwarePlaythrough)
        }
        NoirSection("Starting", footer: "With this on, Record waits until the input gets louder than the level.") {
            Toggle("Start recording when there is sound", isOn: r.soundActivated)
            NumberSetting(title: "Sound level", value: r.soundActivationLevelDB, range: -80...0, step: 1, unit: "dB", fractionDigits: 0)
                .disabled(!settings.prefs.recording.soundActivated)
        }
        NoirSection("New recordings") {
            NoirPicker("Name new recordings", selection: naming) {
                Text("Recording 1, Recording 2").tag(Naming.number)
                Text("Date and time").tag(Naming.dateTime)
                Text("A name you choose").tag(Naming.custom)
            }
            if naming.wrappedValue == .custom {
                NoirRow("Name") { TextField("Name", text: r.customTrackName).frame(maxWidth: 200) }
            }
            NumberSetting(title: "Save recorded audio every", value: r.autoSaveInterval, range: 1...60, step: 1, unit: "s", fractionDigits: 0)
        }
        NoirSection("Punch in", footer: "Punch in records over part of a track: Playback › Punch In.") {
            NumberSetting(title: "Play before punching in", value: r.preRoll, range: 0...30, step: 0.5, unit: "s")
            NumberSetting(title: "Blend the punch-in edges", value: r.crossfadeMilliseconds, range: 0...200, step: 5, unit: "ms", fractionDigits: 0)
        }
    }
}

/// Microphone access with its live status and the button that opens the right System Settings pane.
struct MicrophoneSection: View {
    @State private var mic = MicrophonePermission.status

    var body: some View {
        NoirSection("Microphone", footer: "Sonique opens the input only while you record or monitor. Nothing is recorded unless you press Record.") {
            NoirRow("Access", detailText: detail) {
                HStack(spacing: 8) {
                    Label(statusText, systemImage: mic.isGranted ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(mic.isGranted ? Noir.ok : Noir.warn)
                        .font(.body)
                    if !mic.isGranted, let url = MicrophonePermission.settingsURL {
                        Button("Open Settings") { NSWorkspace.shared.open(url) }.buttonStyle(.noirCompact)
                    }
                }
            }
        }
        .onAppear { mic = MicrophonePermission.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in mic = MicrophonePermission.status }
    }

    private var statusText: String {
        switch mic {
        case .authorized: "Allowed"
        case .notDetermined: "Not asked yet"
        case .denied: "Not allowed"
        case .restricted: "Blocked"
        }
    }

    private var detail: String? {
        switch mic {
        case .authorized: nil
        case .notDetermined: "Sonique asks the first time you record"
        case .denied: "Turn Sonique on under Microphone in System Settings"
        case .restricted: "A profile on this Mac blocks the microphone"
        }
    }
}

/// Device choices saved to settings (no project open, so no engine is running).
struct OfflineAudioSetupForm: View {
    @Bindable var settings: AppSettings
    @State private var devices: [AudioDeviceInfo] = []

    private var outputs: [AudioDeviceInfo] { devices.filter { $0.outputChannels > 0 } }
    private var inputs: [AudioDeviceInfo] { devices.filter { $0.inputChannels > 0 } }

    var body: some View {
        NoirSection("Output") {
            DevicePicker(title: "Device", devices: outputs, isOutput: true, followsSystem: settings.prefs.audio.followSystemOutput,
                         uid: settings.prefs.audio.outputDeviceUID) { uid in
                settings.prefs.audio.followSystemOutput = uid == nil
                if let uid { settings.prefs.audio.outputDeviceUID = uid }
            }
        }
        NoirSection("Input") {
            DevicePicker(title: "Device", devices: inputs, isOutput: false, followsSystem: settings.prefs.audio.followSystemInput,
                         uid: settings.prefs.audio.inputDeviceUID) { uid in
                settings.prefs.audio.followSystemInput = uid == nil
                if let uid { settings.prefs.audio.inputDeviceUID = uid }
            }
            NoirPicker("Recording channels", selection: $settings.prefs.audio.inputChannelCount) {
                Text("Mono").tag(1)
                Text("Stereo").tag(2)
            }
        }
        NoirSection("Latency", footer: "Smaller buffers lower the delay you hear while monitoring, but use more of your Mac's power. Open a project to measure and correct latency.") {
            NoirPicker("Buffer size", selection: $settings.prefs.audio.bufferSize) {
                ForEach([32, 64, 128, 256, 512, 1024, 2048, 4096], id: \.self) { Text("\($0) samples").tag($0) }
            }
        }
        .onAppear { devices = AudioHardware.devices() }
    }
}

// MARK: Playback

struct PlaybackPane: View {
    @Bindable var settings: AppSettings
    private var p: Binding<Preferences.Playback> { $settings.prefs.playback }

    /// One setting for what the view does while playing (A-22).
    enum Follow: Hashable { case page, smooth, centered, off }

    private var follow: Binding<Follow> {
        Binding(get: {
            if settings.prefs.playback.pinnedPlayhead { return .centered }
            switch settings.prefs.playback.autoScroll {
            case .page: return .page
            case .smooth: return .smooth
            case .off: return .off
            }
        }, set: { f in
            settings.prefs.playback.pinnedPlayhead = f == .centered
            switch f {
            case .page, .centered: settings.prefs.playback.autoScroll = .page
            case .smooth: settings.prefs.playback.autoScroll = .smooth
            case .off: settings.prefs.playback.autoScroll = .off
            }
        })
    }

    var body: some View {
        NoirSection("Playing") {
            Toggle("Space plays only the selection when there is one", isOn: p.spacePlaysSelection)
            NoirPicker("While playing, the view", selection: follow) {
                Text("Follows page by page").tag(Follow.page)
                Text("Scrolls smoothly").tag(Follow.smooth)
                Text("Keeps the playhead centered").tag(Follow.centered)
                Text("Stays put").tag(Follow.off)
            }
            NoirPicker("Solo plays", selection: p.soloMode) {
                Text("Every soloed track").tag(Preferences.Playback.SoloMode.additive)
                Text("Only the last one soloed").tag(Preferences.Playback.SoloMode.exclusive)
            }
            Toggle("Play at Speed keeps the pitch", isOn: p.playAtSpeedPreservesPitch)
        }
        NoirSection("Previews") {
            NumberSetting(title: "When previewing a cut, play before", value: p.cutPreviewBefore, range: 0...10, step: 0.5, unit: "s")
            NumberSetting(title: "And after", value: p.cutPreviewAfter, range: 0...10, step: 0.5, unit: "s")
            NumberSetting(title: "Edge preview length", value: p.playBeforeAfter, range: 0...10, step: 0.5, unit: "s")
            NumberSetting(title: "Effect preview length", value: p.effectsPreviewLength, range: 1...30, step: 1, unit: "s", fractionDigits: 0)
        }
        NoirSection("Moving the playhead", footer: "Jump Back a Little and Jump Ahead a Little use the small step; Jump Back Further and Jump Ahead Further the big one.") {
            NumberSetting(title: "Small step", value: p.seekShort, range: 0.1...30, step: 0.5, unit: "s")
            NumberSetting(title: "Big step", value: p.seekLong, range: 1...120, step: 1, unit: "s", fractionDigits: 0)
        }
    }
}

extension SampleFormat {
    /// "16-bit", "24-bit", "32-bit float".
    var displayName: String {
        switch self {
        case .int16: "16-bit"
        case .int24: "24-bit"
        case .float32: "32-bit float"
        }
    }
}
