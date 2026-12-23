import Foundation
import SoniqueCore

/// Every user preference, grouped by Settings pane. Persisted as one JSON value so it can be
/// reset, exported, and captured in Workspaces. Unknown/missing keys decode to defaults.
public struct Preferences: Codable, Hashable, Sendable {
    public struct Audio: Codable, Hashable, Sendable {
        public var outputDeviceUID: String?
        public var inputDeviceUID: String?
        public var followSystemOutput = true
        public var followSystemInput = true
        public var bufferSize = 512
        public var inputChannelCount = 2
        /// User latency correction per device UID, milliseconds.
        public var latencyOffsets: [String: Double] = [:]
        public var exclusiveMode = false
    }

    public struct Playback: Codable, Hashable, Sendable {
        public enum SoloMode: String, Codable, Sendable, CaseIterable { case exclusive = "Exclusive", additive = "Additive" }
        public enum AutoScroll: String, Codable, Sendable, CaseIterable { case page = "Page", smooth = "Smooth", off = "Off" }
        public var cutPreviewBefore = 2.0
        public var cutPreviewAfter = 1.0
        public var seekShort = 1.0
        public var seekLong = 15.0
        public var playBeforeAfter = 1.0
        public var effectsPreviewLength = 6.0
        public var playAtSpeedPreservesPitch = true
        public var soloMode = SoloMode.additive
        public var autoScroll = AutoScroll.page
        public var pinnedPlayhead = false
        /// "Space plays only the selection when there is one" (off; UX rebuild §1.10).
        public var spacePlaysSelection = false

        public init() {}

        /// Settings saved before a key existed decode with its default (keys added later never reset the rest).
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Playback()
            func v<T: Decodable>(_ k: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? fallback }
            cutPreviewBefore = v(.cutPreviewBefore, d.cutPreviewBefore)
            cutPreviewAfter = v(.cutPreviewAfter, d.cutPreviewAfter)
            seekShort = v(.seekShort, d.seekShort)
            seekLong = v(.seekLong, d.seekLong)
            playBeforeAfter = v(.playBeforeAfter, d.playBeforeAfter)
            effectsPreviewLength = v(.effectsPreviewLength, d.effectsPreviewLength)
            playAtSpeedPreservesPitch = v(.playAtSpeedPreservesPitch, d.playAtSpeedPreservesPitch)
            soloMode = v(.soloMode, d.soloMode)
            autoScroll = v(.autoScroll, d.autoScroll)
            pinnedPlayhead = v(.pinnedPlayhead, d.pinnedPlayhead)
            spacePlaysSelection = v(.spacePlaysSelection, d.spacePlaysSelection)
        }
    }

    public struct Recording: Codable, Hashable, Sendable {
        public var overdub = true
        public var softwarePlaythrough = false
        public var soundActivated = false
        public var soundActivationLevelDB = -50.0
        public var preRoll = 5.0
        public var crossfadeMilliseconds = 10.0
        public var nameTracksWithDateTime = false
        public var customTrackName = ""
        public var autoSaveInterval = 5.0
        public var countdown = true
        public var metronome = false
        public var leadIn = 0.0
    }

    public struct Quality: Codable, Hashable, Sendable {
        public var defaultSampleRate = 48_000.0
        public var defaultSampleFormat = SampleFormat.float32
        public var highQualityResampling = true
        public var keepNativeRateOnImport = false
    }

    public struct Interface: Codable, Hashable, Sendable {
        /// Sonique is always dark; the only choice left is High Contrast. Auto and Light stay as cases so
        /// settings saved by older versions still decode (both now mean Dark).
        public enum Theme: String, Codable, Sendable, CaseIterable { case auto = "Auto", light = "Light", dark = "Dark", highContrast = "High Contrast" }
        public var theme = Theme.dark
        public var showTrackMeters = true
        public var showClipHeaders = true
        public var showHomeOnLaunch = true
        public var defaultTempo = 120.0
        public var defaultTimeSignatureUpper = 4
        public var defaultTimeSignatureLower = 4
        public var timeFormat = TimeFormat.hhmmssMilliseconds
        public var meterStyle = MeterStyle.gradient
    }

    public enum MeterStyle: String, Codable, Sendable, CaseIterable { case gradient = "Gradient", rms = "RMS", bars = "Bars" }

    public struct Tracks: Codable, Hashable, Sendable {
        public var defaultView = TrackViewMode.waveform
        public var waveformScale = WaveformScale.linear
        public var sampleDisplay = SampleDisplay.stemPlot
        public var clipStyle = ClipStyle.modern
        public var showRMS = true
    }

    public struct Behaviors: Codable, Hashable, Sendable {
        public var edit = EditBehavior()
        /// Off for new installs: stray keys must never make markers (T-17, C-12, A-33).
        public var typeToCreateLabel = false
        public var snapToClipsAndLabels = true
        public var nudgeAmount = 0.1
        /// "Ask before removing a track with audio" (on for new installs, C-27).
        public var confirmTrackRemoval = true
        public var alignMovesSelection = true
    }

    public struct ImportExport: Codable, Hashable, Sendable {
        public enum ImportMode: String, Codable, Sendable, CaseIterable { case separateTracks = "Separate tracks", sequential = "One after another" }
        public var importMode = ImportMode.separateTracks
        public var normalizeOnExport = false
        public var trimSilenceOnExport = false
        public var includeMasterEffects = true
        public var revealInFinderAfterExport = false
        public var notifyOnLongExports = false
        public var lastExportFormat = "wav"
        public var lastExportSettingsJSON: Data?
        public var exportMultipleNameTemplate = "{number} - {marker}"
    }

    public struct Effects: Codable, Hashable, Sendable {
        public enum Grouping: String, Codable, Sendable, CaseIterable { case byType = "By type", byPublisher = "By publisher", flat = "Flat" }
        public var grouping = Grouping.byType
        public var scanAudioUnits = true
        public var disabledEffects: Set<String> = []
        public var favoriteEffects: Set<String> = []
    }

    public struct Shortcuts: Codable, Hashable, Sendable {
        /// New installs use the Sonique keymap (UX rebuild §1.4); stored settings keep theirs.
        public var keymap = Keymap.defaultID
        /// Command ID → shortcut (e.g. "cmd+shift+k"); empty string removes the default.
        public var overrides: [String: String] = [:]
    }

    public var audio = Audio()
    public var playback = Playback()
    public var recording = Recording()
    public var quality = Quality()
    public var interface = Interface()
    public var tracks = Tracks()
    public var behaviors = Behaviors()
    public var spectrogram = SpectrogramSettings.default
    public var importExport = ImportExport()
    public var effects = Effects()
    public var shortcuts = Shortcuts()
    public var onboardingCompleted = false
    public var workspace = "Modern"
    /// Effects opened most recently, newest first (the EFFECT picker's "Recent").
    public var recentEffects: [String] = []

    public init() {}

    /// The "New audio tracks" settings, for every way a track is made: Add Track, import, recording and
    /// templates (A-10).
    public func applyNewTrackDefaults(to t: inout Track) {
        guard t.kind == .audio else { return }
        t.view.mode = tracks.defaultView
        t.view.waveformScale = tracks.waveformScale
        t.view.sampleDisplay = tracks.sampleDisplay
        t.view.clipStyle = tracks.clipStyle
        t.view.showRMS = tracks.showRMS
        t.view.spectrogram = spectrogram
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Preferences()
        audio = (try? c.decode(Audio.self, forKey: .audio)) ?? d.audio
        playback = (try? c.decode(Playback.self, forKey: .playback)) ?? d.playback
        recording = (try? c.decode(Recording.self, forKey: .recording)) ?? d.recording
        quality = (try? c.decode(Quality.self, forKey: .quality)) ?? d.quality
        interface = (try? c.decode(Interface.self, forKey: .interface)) ?? d.interface
        tracks = (try? c.decode(Tracks.self, forKey: .tracks)) ?? d.tracks
        behaviors = (try? c.decode(Behaviors.self, forKey: .behaviors)) ?? d.behaviors
        spectrogram = (try? c.decode(SpectrogramSettings.self, forKey: .spectrogram)) ?? d.spectrogram
        importExport = (try? c.decode(ImportExport.self, forKey: .importExport)) ?? d.importExport
        effects = (try? c.decode(Effects.self, forKey: .effects)) ?? d.effects
        shortcuts = (try? c.decode(Shortcuts.self, forKey: .shortcuts)) ?? d.shortcuts
        onboardingCompleted = (try? c.decode(Bool.self, forKey: .onboardingCompleted)) ?? false
        workspace = (try? c.decode(String.self, forKey: .workspace)) ?? "Modern"
        recentEffects = (try? c.decode([String].self, forKey: .recentEffects)) ?? []
    }
}

/// Observable owner of `Preferences`, persisted to UserDefaults on every change.
@MainActor
@Observable
public final class AppSettings {
    public static let shared = AppSettings()
    private static let key = "SoniquePreferences.v1"
    @ObservationIgnored private let defaults: UserDefaults

    public var prefs: Preferences {
        didSet { if prefs != oldValue { save() } }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let d = defaults.data(forKey: AppSettings.key), let p = try? JSONDecoder().decode(Preferences.self, from: d) {
            prefs = p
        } else {
            prefs = Preferences()
        }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(prefs) { defaults.set(d, forKey: AppSettings.key) }
    }

    /// Advanced ▸ Reset all settings.
    public func resetAll() {
        let onboarding = prefs.onboardingCompleted
        prefs = Preferences()
        prefs.onboardingCompleted = onboarding
    }
}
