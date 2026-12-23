import Foundation

/// The Settings window's ten panes (UX rebuild §1.10, A-13): General · Audio · Recording · Playback · Editing ·
/// Appearance · Export and Files · Effects and Plug-ins · Shortcuts · Advanced (spectrograms, macros, scripts).
public enum SettingsPane: String, CaseIterable, Identifiable, Sendable {
    case general, audioSetup, recording, playback, editing, appearance, files, effects, shortcuts, advanced

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: "General"
        case .audioSetup: "Audio"
        case .recording: "Recording"
        case .playback: "Playback"
        case .editing: "Editing"
        case .appearance: "Appearance"
        case .files: "Export and Files"
        case .effects: "Effects and Plug-ins"
        case .shortcuts: "Shortcuts"
        case .advanced: "Advanced"
        }
    }

    public var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .audioSetup: "hifispeaker.2"
        case .recording: "record.circle"
        case .playback: "play.circle"
        case .editing: "scissors"
        case .appearance: "paintbrush"
        case .files: "folder"
        case .effects: "slider.horizontal.3"
        case .shortcuts: "keyboard"
        case .advanced: "wrench.and.screwdriver"
        }
    }

    /// The row titles each pane holds, word for word, so the sidebar search finds a pane by any setting in it
    /// (a test checks that each one is a title in the Settings source, A-41).
    public var keywords: [String] {
        switch self {
        case .general: ["Check for updates automatically", "How often", "Get beta versions", "Show Home when Sonique opens",
                        "Ask before removing a track with audio", "Save a Diagnostics Report…", "Reset All Settings…"]
        case .audioSetup: ["Access", "Device", "Recording channels", "Buffer size", "Device sample rate", "Latency correction", "Microphone"]
        case .recording: ["Play other tracks while recording", "Count in before recording", "Click while recording",
                          "Hear the input while recording", "Start recording when there is sound", "Sound level",
                          "Name new recordings", "Save recorded audio every", "Play before punching in", "Blend the punch-in edges"]
        case .playback: ["Space plays only the selection when there is one", "While playing, the view", "Solo plays",
                         "Play at Speed keeps the pitch", "When previewing a cut, play before", "And after",
                         "Edge preview length", "Effect preview length", "Small step", "Big step"]
        case .editing: ["When you delete audio", "Paste inserts and pushes later audio right", "With nothing selected, edits apply to all tracks",
                        "Keep all tracks in time when an edit changes the length", "Snap to clip edges and markers", "Nudge amount",
                        "Align commands move the selection too", "Type to create a marker", "View", "Waveform scale",
                        "Zoomed-in samples", "Clip style", "Show RMS inside the waveform"]
        case .appearance: ["Increase contrast", "Show clip names above clips", "Show a level meter in each track header", "Meter style"]
        case .files: ["Several files go", "Keep each file's own sample rate", "Show the file in Finder when done",
                      "Notify me when a long export finishes", "Sample rate", "Sample format", "Tempo", "Time signature",
                      "Time format", "Clear Recent Projects", "Effect presets", "Macros", "Working files", "Clean Up"]
        case .effects: ["Group effects", "Audio Units", "Plug-ins", "Look for new Audio Units"]
        case .shortcuts: ["Shortcut set", "Keyboard shortcuts", "Restore Defaults"]
        case .advanced: ["Spectrograms", "Algorithm", "Window size", "Window type", "Zero padding", "Scale", "Colors",
                         "Allow selecting by frequency", "Macro Manager", "Stop at the first step that fails", "Time limit",
                         "Open the Script Console when a script runs", "Allow Safari Web Inspector to debug scripts"]
        }
    }

    /// Panes whose title or settings match `query` (all panes for an empty query).
    public static func matching(_ query: String) -> [SettingsPane] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return allCases }
        return allCases.filter { p in
            p.title.localizedCaseInsensitiveContains(q) || p.keywords.contains { $0.localizedCaseInsensitiveContains(q) }
        }
    }

    /// The settings in a pane that match `query` (shown under the pane in the sidebar).
    public func matchingKeywords(_ query: String) -> [String] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return keywords.filter { $0.localizedCaseInsensitiveContains(q) }
    }
}
