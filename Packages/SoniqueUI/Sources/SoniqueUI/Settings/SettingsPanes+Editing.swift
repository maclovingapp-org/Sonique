import SoniqueCore
import SoniqueDSP
import SwiftUI

// MARK: Appearance

struct AppearancePane: View {
    @Bindable var settings: AppSettings
    private var i: Binding<Preferences.Interface> { $settings.prefs.interface }

    var body: some View {
        NoirSection("Look", footer: "Sonique is always dark. Increase contrast adds stronger edges, lines and secondary text; it also follows the system setting.") {
            Toggle("Increase contrast", isOn: Binding(get: { i.wrappedValue.theme == .highContrast }, set: { i.wrappedValue.theme = $0 ? .highContrast : .dark }))
            Toggle("Show clip names above clips", isOn: i.showClipHeaders)
        }
        NoirSection("Meters") {
            Toggle("Show a level meter in each track header", isOn: i.showTrackMeters)
            NoirPicker("Meter style", selection: i.meterStyle) {
                Text("Smooth color").tag(Preferences.MeterStyle.gradient)
                Text("Average level").tag(Preferences.MeterStyle.rms)
                Text("Segments").tag(Preferences.MeterStyle.bars)
            }
        }
    }
}

// MARK: Editing

struct EditingPane: View {
    @Bindable var settings: AppSettings
    private var t: Binding<Preferences.Tracks> { $settings.prefs.tracks }
    private var b: Binding<Preferences.Behaviors> { $settings.prefs.behaviors }

    var body: some View {
        NoirSection("Editing", footer: "With tracks kept in time, deleting time removes it from every track, so nothing drifts out of step.") {
            NoirPicker("When you delete audio", selection: b.edit.ripple) {
                Text("Close the gap in that clip only").tag(EditBehavior.Ripple.clip)
                Text("Move later clips and markers left").tag(EditBehavior.Ripple.track)
            }
            Toggle("Paste inserts and pushes later audio right", isOn: b.edit.pasteInserts)
            Toggle("With nothing selected, edits apply to all tracks", isOn: b.edit.selectAllIfNoneSelected)
            Toggle("Keep all tracks in time when an edit changes the length", isOn: b.edit.syncLock)
        }
        NoirSection("Moving and snapping") {
            Toggle("Snap to clip edges and markers", isOn: b.snapToClipsAndLabels)
            NumberSetting(title: "Nudge amount", value: b.nudgeAmount, range: 0.001...10, step: 0.01, unit: "s", fractionDigits: 3)
            Toggle("Align commands move the selection too", isOn: b.alignMovesSelection)
        }
        NoirSection("Markers", footer: "With a marker track selected, start typing to add a marker at the playhead.") {
            Toggle("Type to create a marker", isOn: b.typeToCreateLabel)
        }
        NoirSection("New audio tracks", footer: "Applies to tracks you add, import or record from now on. Change a track from its … menu.") {
            NoirPicker("View", selection: t.defaultView) {
                Text("Waveform").tag(TrackViewMode.waveform)
                Text("Spectrogram").tag(TrackViewMode.spectrogram)
                Text("Waveform and spectrogram").tag(TrackViewMode.multiview)
            }
            NoirPicker("Waveform scale", selection: t.waveformScale) {
                Text("Linear").tag(WaveformScale.linear)
                Text("Decibels").tag(WaveformScale.decibels)
            }
            NoirPicker("Zoomed-in samples", selection: t.sampleDisplay) {
                Text("Stems").tag(SampleDisplay.stemPlot)
                Text("Connected dots").tag(SampleDisplay.connectDots)
            }
            NoirPicker("Clip style", selection: t.clipStyle) {
                Text("Modern").tag(ClipStyle.modern)
                Text("Classic").tag(ClipStyle.classic)
                Text("Minimal").tag(ClipStyle.minimal)
            }
            Toggle("Show RMS inside the waveform", isOn: t.showRMS)
        }
    }
}

// MARK: Advanced

/// Spectrograms, macros and scripts: expert settings out of the everyday panes (A-13).
struct AdvancedPane: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Text("Spectrograms").font(Noir.sheetTitleFont).foregroundStyle(Noir.ink).accessibilityAddTraits(.isHeader)
        SpectrogramsPane(settings: settings)
        Text("Macros and Scripts").font(Noir.sheetTitleFont).foregroundStyle(Noir.ink).padding(.top, 8).accessibilityAddTraits(.isHeader)
        AutomationPane()
    }
}

struct SpectrogramsPane: View {
    @Bindable var settings: AppSettings
    private var s: Binding<SpectrogramSettings> { $settings.prefs.spectrogram }

    var body: some View {
        NoirSection("Analysis") {
            NoirPicker("Algorithm", selection: s.algorithm) {
                Text("Frequencies").tag(SpectrogramSettings.Algorithm.frequencies)
                Text("Reassignment").tag(SpectrogramSettings.Algorithm.reassignment)
                Text("Pitch (EAC)").tag(SpectrogramSettings.Algorithm.pitchEAC)
            }
            NoirPicker("Window size", selection: s.windowSize) {
                ForEach([128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768], id: \.self) { Text("\($0)").tag($0) }
            }
            NoirPicker("Window type", selection: s.window) {
                ForEach(WindowFunction.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            NoirPicker("Zero padding", selection: s.zeroPadding) {
                ForEach([1, 2, 4, 8, 16], id: \.self) { Text("\($0)×").tag($0) }
            }
        }
        NoirSection("Display", footer: "These are the settings for new tracks. Each track can change its own from the track menu.") {
            NoirPicker("Scale", selection: s.scale) {
                Text("Linear").tag(SpectrogramSettings.Scale.linear)
                Text("Logarithmic").tag(SpectrogramSettings.Scale.logarithmic)
                Text("Mel").tag(SpectrogramSettings.Scale.mel)
                Text("Bark").tag(SpectrogramSettings.Scale.bark)
                Text("ERB").tag(SpectrogramSettings.Scale.erb)
                Text("Period").tag(SpectrogramSettings.Scale.period)
            }
            NoirPicker("Colors", selection: s.colormap) {
                Text("Roseus").tag(SpectrogramSettings.Colormap.roseus)
                Text("Classic").tag(SpectrogramSettings.Colormap.colorClassic)
                Text("Greyscale").tag(SpectrogramSettings.Colormap.grayscale)
                Text("Inverse greyscale").tag(SpectrogramSettings.Colormap.inverseGrayscale)
                Text("Viridis").tag(SpectrogramSettings.Colormap.viridis)
                Text("Magma").tag(SpectrogramSettings.Colormap.magma)
                Text("Sonique").tag(SpectrogramSettings.Colormap.sonique)
            }
            NumberSetting(title: "Lowest frequency", value: s.minFrequency, range: 0...20_000, step: 10, unit: "Hz", fractionDigits: 0)
            NumberSetting(title: "Highest frequency", value: s.maxFrequency, range: 100...96_000, step: 100, unit: "Hz", fractionDigits: 0)
            NumberSetting(title: "Volume", value: s.gainDB, range: 0...100, step: 1, unit: "dB", fractionDigits: 0)
            NumberSetting(title: "Range", value: s.rangeDB, range: 10...150, step: 5, unit: "dB", fractionDigits: 0)
            NumberSetting(title: "High boost", value: s.highBoostDBPerDecade, range: 0...60, step: 1, unit: "dB/dec", fractionDigits: 0)
            Toggle("Allow selecting by frequency", isOn: s.spectralSelection)
        }
        NoirSection {
            RestoreDefaultsRow(detail: "Spectrogram settings for new tracks") { settings.prefs.spectrogram = .default }
        }
    }
}
