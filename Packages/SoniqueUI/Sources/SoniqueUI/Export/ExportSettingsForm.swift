import SoniqueCore
import SoniqueIO
import SwiftUI

/// Format + quality controls shared by Export, Export Multiple and Export and Share.
struct ExportSettingsForm: View {
    @Binding var settings: ExportSettings
    let projectRate: Double

    private var rates: [Double] {
        let r = settings.format.supportedSampleRates
        return r.isEmpty ? ProjectRates.all : r
    }

    var body: some View {
        NoirSection("Format") {
            NoirPicker("Format", selection: Binding(get: { settings.format }, set: { f in
                var s = ExportSettings.defaults(for: f)
                s.sampleRate = f.supportedSampleRates.isEmpty || f.supportedSampleRates.contains(settings.sampleRate) ? settings.sampleRate : (f.supportedSampleRates.last ?? 48_000)
                s.channelCount = min(settings.channelCount, f.maxChannels)
                settings = s
            })) {
                ForEach(ExportFormat.allCases.filter(\.isAvailable), id: \.self) { Text($0.displayName).tag($0) }
            }
            NoirPicker("Channels", selection: $settings.channelCount) {
                Text("Mono").tag(1)
                if settings.format.maxChannels >= 2 { Text("Stereo").tag(2) }
            }
            NoirPicker("Sample rate", selection: $settings.sampleRate) {
                ForEach(rates, id: \.self) { r in Text(r == projectRate ? "\(ProjectRates.label(r)) (project)" : ProjectRates.label(r)).tag(r) }
            }
        }
        NoirSection("Quality") { quality }
    }

    @ViewBuilder private var quality: some View {
        switch settings.format {
        case .wav, .aiff, .caf:
            NoirPicker("Encoding", selection: $settings.pcmFormat) {
                Text("16-bit PCM").tag(ExportSettings.PCMFormat.int16)
                Text("24-bit PCM").tag(ExportSettings.PCMFormat.int24)
                Text("32-bit PCM").tag(ExportSettings.PCMFormat.int32)
                Text("32-bit float").tag(ExportSettings.PCMFormat.float32)
            }
            if !settings.pcmFormat.isFloat { ditherPicker }
        case .flac:
            NoirPicker("Bit depth", selection: $settings.flacBitDepth) { Text("16-bit").tag(16); Text("24-bit").tag(24) }
            NoirRow("Compression level", detail: "Higher is smaller and slower") { NoirNumberField("Compression level", value: $settings.flacLevel, in: 0...8, fieldWidth: 36) }
            ditherPicker
        case .alac:
            NoirPicker("Bit depth", selection: $settings.alacBitDepth) { Text("16-bit").tag(16); Text("24-bit").tag(24) }
            ditherPicker
        case .aac:
            NoirPicker("Mode", selection: $settings.aacMode) { Text("Constant bit rate").tag(ExportSettings.AACMode.cbr); Text("Variable bit rate").tag(ExportSettings.AACMode.vbr) }
            if settings.aacMode == .cbr {
                NoirPicker("Bit rate", selection: $settings.aacBitrate) { ForEach([64, 96, 128, 160, 192, 256, 320], id: \.self) { Text("\($0) kbps").tag($0) } }
            } else {
                NoirRow("Quality") {
                    NoirSlider("Quality", value: Binding(get: { Double(settings.aacVBRQuality) }, set: { settings.aacVBRQuality = Int($0.rounded()) }), in: 0...127, step: 1,
                               valueText: { "\(Int($0))" })
                        .frame(maxWidth: 220)
                }
            }
        case .mp3:
            NoirPicker("Mode", selection: $settings.mp3Mode) {
                Text("Constant").tag(ExportSettings.MP3Mode.cbr); Text("Average").tag(ExportSettings.MP3Mode.abr); Text("Variable").tag(ExportSettings.MP3Mode.vbr)
            }
            if settings.mp3Mode == .vbr {
                NoirPicker("Quality", selection: $settings.mp3VBRQuality) { ForEach(0...9, id: \.self) { Text($0 == 0 ? "0 (best)" : ($0 == 9 ? "9 (smallest)" : "\($0)")).tag($0) } }
            } else {
                NoirPicker("Bit rate", selection: $settings.mp3Bitrate) { ForEach([64, 96, 128, 160, 192, 224, 256, 320], id: \.self) { Text("\($0) kbps").tag($0) } }
            }
            if settings.channelCount == 2 {
                NoirPicker("Channel mode", selection: $settings.mp3ChannelMode) { Text("Joint stereo").tag(ExportSettings.MP3ChannelMode.joint); Text("Stereo").tag(ExportSettings.MP3ChannelMode.stereo) }
            }
        case .opus:
            NoirPicker("Bit rate", selection: $settings.opusBitrate) { ForEach([24, 32, 48, 64, 96, 128, 160, 192, 256], id: \.self) { Text("\($0) kbps").tag($0) } }
            Toggle("Variable bit rate", isOn: $settings.opusVBR)
            NoirPicker("Optimize for", selection: $settings.opusApplication) {
                Text("Music").tag(ExportSettings.OpusApplication.audio); Text("Voice").tag(ExportSettings.OpusApplication.voip); Text("Low delay").tag(ExportSettings.OpusApplication.lowdelay)
            }
        case .ogg:
            NoirRow("Quality") {
                NoirSlider("Quality", value: $settings.vorbisQuality, in: 0...10, step: 1, valueText: { "\(Int($0))" }).frame(maxWidth: 220)
            }
        case .amr:
            NoirNote("AMR-NB is fixed at 8 kHz mono.")
        }
        Toggle("High-quality resampling", isOn: $settings.highQualityResampling)
    }

    private var ditherPicker: some View {
        NoirPicker("Dither", selection: $settings.dither) {
            Text("None").tag(DitherType.none); Text("Rectangle").tag(DitherType.rectangle)
            Text("Triangle").tag(DitherType.triangle); Text("Shaped").tag(DitherType.shaped)
        }
    }
}

extension DocumentModel {
    /// Last-used export settings (Preferences), or format defaults at the project rate.
    var lastExportSettings: ExportSettings {
        if let d = settings.prefs.importExport.lastExportSettingsJSON, let s = try? JSONDecoder().decode(ExportSettings.self, from: d) { return s }
        var s = ExportSettings.defaults(for: .wav)
        s.sampleRate = project.sampleRate
        s.channelCount = min(max(project.audioTracks.map(\.channelCount).max() ?? 2, 1), 2)
        return s
    }

    func rememberExportSettings(_ s: ExportSettings) {
        settings.prefs.importExport.lastExportSettingsJSON = try? JSONEncoder().encode(s)
        settings.prefs.importExport.lastExportFormat = s.format.rawValue
    }
}
