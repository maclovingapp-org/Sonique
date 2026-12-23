import AppKit
import SoniqueCore
import SoniqueDSP

/// Search titles, keywords and hidden aliases (C-21, C-35, C-36). The registry title stays the menu
/// title; Search shows `searchTitle`, which says where a short title belongs ("Snap: Off").
extension CommandRegistry {
    /// Commands kept only for 1.1.1 scripts, macros and the Audacity keymap.
    static let hiddenAliases: Set<CommandID> = [
        "transport.stop", "transport.pause", "transport.playStopSetCursor", "transport.pinnedHead",
        "edit.addLabel", "tracks.effectsRack", "fx.addRealtime", "an.plotSpectrumPanel",
        "view.zoomNormal", "view.zoomToggle", "view.skipToSelectionStart", "view.skipToSelectionEnd",
        "view.scrollLeftPage", "view.scrollRightPage",
    ]

    func describeForSearch() {
        for id in Self.hiddenAliases { describe(id, hidden: true) }
        // Deck key names.
        describe("edit.trim", short: "Trim")
        describe("fx.sonique.fadeIn", short: "Fade In")
        describe("fx.sonique.fadeOut", short: "Fade Out")
        describe("fx.sonique.normalize", short: "Normalize")
        for f in TimeFormat.allCases { describe(CommandID("view.timeFormat.\(f.id)"), search: "Time Format: \(f.rawValue)") }
        for s in SnapMode.allCases { describe(CommandID("view.snap.\(s.id)"), search: "Snap: \(s.menuTitle)", keywords: ["grid"]) }
        describe("view.snapEdges", search: "Snap to Clip and Marker Edges")
        for c in TrackColor.allCases { describe(CommandID("tracks.color.\(c.rawValue)"), search: "Track Color: \(c.displayName)", keywords: ["colour"]) }
        for m in TrackViewMode.allCases {
            let title = m == .multiview ? "Waveform and Spectrogram" : m.rawValue.capitalized
            describe(CommandID("view.trackView.\(m.rawValue)"), search: "Track Display: \(title)")
        }
        for t in EditTool.allCases { describe(CommandID("tools.tool.\(t.rawValue)"), search: "Pointer Tool: \(t.title)") }
        for p in PanelKind.allCases { describe(CommandID("view.panel.\(p.rawValue)"), search: "Show \(p.title)", keywords: ["panel", "window"]) }
        for (n, w) in Workspace.numbered { describe(CommandID("view.workspace.\(n)"), search: "Layout: \(w.name)") }
        for op in Edit.LabeledAudioOperation.allCases { describe(CommandID("edit.labeled.\(op)"), keywords: ["chapter", "range"]) }
        describe("tracks.addMono", search: "Add Audio Track", keywords: ["new track", "mono"])
        describe("tracks.addStereo", search: "Add Stereo Audio Track", keywords: ["new track"])
        describe("tracks.addLabel", search: "Add Marker Track", keywords: ["chapters", "label"])
        describe("tracks.addTime", search: "Add Time Track", keywords: ["speed curve"])
        describe("file.revert", search: "Revert to Last Saved Version", keywords: ["undo all"])
        describe("file.browseVersions", search: "Revert to: Browse All Versions…")
        describe("file.importAudio", keywords: ["import", "open", "music", "mp3", "wav"])
        describe("file.exportAudio", keywords: ["mp3", "wav", "save as audio", "bounce", "render"])
        describe("file.exportChapters", keywords: ["chapters", "json", "podcast"])
        describe("file.exportLabels", keywords: ["chapters", "text"])
        describe("file.metadata", keywords: ["tags", "title", "artist", "artwork", "id3"])
        describe("edit.addLabelAtPlayback", keywords: ["chapter", "flag", "label", "bookmark"])
        describe("edit.delete", keywords: ["remove", "erase", "cut out"])
        describe("edit.silence", keywords: ["mute part", "quiet"])
        describe("edit.rippleDelete", keywords: ["close gap", "ripple"])
        describe("edit.trim", keywords: ["crop", "keep"])
        describe("select.none", keywords: ["clear selection", "none"])
        describe("transport.playStop", keywords: ["pause", "stop", "listen"])
        describe("transport.record", keywords: ["microphone", "voice"])
        describe("transport.audioSetup", keywords: ["microphone", "input", "output", "device", "headphones"])
        describe("tools.commandPalette", keywords: ["find", "command palette"])
        describe("view.panel.loudness", keywords: ["lufs", "loud", "level", "-16"])
        describe("view.panel.mixer", keywords: ["volume", "pan", "balance"])
        describe("tracks.transcribe", keywords: ["speech to text", "captions", "words"])
        describe("file.compact", keywords: ["compact", "free space"])
        // Effects: plain words people type.
        let effectWords: [String: [String]] = [
            "sonique.amplify": ["louder", "quieter", "gain", "volume", "amplify"],
            "sonique.normalize": ["louder", "level", "peak", "volume"],
            "sonique.loudnessNormalization": ["lufs", "podcast", "-16", "louder"],
            "sonique.noiseReduction": ["remove noise", "hiss", "hum", "background noise", "clean"],
            "sonique.compressor": ["even out", "dynamics"],
            "sonique.fadeIn": ["fade"], "sonique.fadeOut": ["fade"],
        ]
        for (id, words) in effectWords { describe(CommandID("fx.\(id)"), keywords: words) }
    }
}

extension SnapMode {
    /// What the Snap menu says ("Tenths of a Second" for deciseconds).
    public var menuTitle: String {
        switch self {
        case .deciseconds: "Tenths of a Second"
        case .centiseconds: "Hundredths of a Second"
        case .bar: "Bars"
        case .beat: "Beats"
        default: rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }

    /// The everyday choices; the rest are under More Units (C-19, T-45).
    public static let everyday: [SnapMode] = [.off, .seconds, .deciseconds]
}

extension PanelKind {
    /// Panels for experts, under View ▸ Panels ▸ Advanced (UX rebuild §1.4).
    public var isAdvanced: Bool {
        switch self {
        case .mixer, .effectsRack, .inspector, .labels, .loudness, .history: false
        default: true
        }
    }

    public static var everyday: [PanelKind] { [.mixer, .effectsRack, .inspector, .labels, .loudness, .history] }
    public static var advanced: [PanelKind] { allCases.filter(\.isAdvanced) }
}

extension EffectDescriptor {
    /// Fade In and Fade Out have nothing to set: they act at once on every surface (C-06).
    public var isInstant: Bool { id == "sonique.fadeIn" || id == "sonique.fadeOut" }

    /// The one plain description used in the picker, the sheet, menus and Search (S-13).
    public var plainSummary: String {
        switch id {
        case "sonique.noiseSuppression": "Reduce background noise in speech."
        case "sonique.normalize": "Adjust volume without clipping the loudest parts."
        case "sonique.loudnessNormalization": "Match clips to a consistent listening volume."
        case "sonique.compressor": "Even out the difference between loud and quiet parts."
        case "sonique.fadeIn": "Start softly and gradually raise the volume."
        case "sonique.fadeOut": "Gradually lower the volume to silence."
        case "sonique.noiseReduction": "Remove noise using a short sample of the background sound."
        case "sonique.amplify": "Make the audio louder or quieter by a set amount."
        default: summary
        }
    }
}

extension DocumentModel {
    /// Why Fade In or Fade Out can't act now: no dragged range, or the audio there is locked.
    public var instantEffectUnavailableReason: String {
        if selection.isCursor { return "Choose Range and drag across the audio first" }
        if let r = lockedSelectionReason { return r }
        if effectTargetTracks.contains(where: { t in t.clips.contains { $0.range.overlaps(selection.range) } }) {
            return "The audio there is locked. Unlock it from the clip's … menu first."
        }
        return "Choose Range and drag across the audio first"
    }

    /// Applies Fade In or Fade Out to the selection at once, with one undo step and a status line.
    public func applyInstantEffect(_ d: EffectDescriptor) {
        guard !selection.isCursor else {
            toast("Choose Range and drag across the audio first", style: .warning)
            return
        }
        noteRecentEffect(d.id)
        if let task = applyEffect(id: d.id, parameters: d.defaultParameters) {
            Task { @MainActor in
                await task.value
                if store.history.currentEntry.name == d.name { hints.show("\(d.name) applied · ⌘Z undoes") }
            }
        }
    }
}
