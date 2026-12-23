import Foundation
import SoniqueCore
import SoniqueDSP

/// Starting points on the Home screen.
public enum ProjectTemplate: String, CaseIterable, Identifiable, Sendable {
    case empty, podcastMono, podcastStereo, musicStereo48k, voiceOver, restoration

    public var id: String { rawValue }

    /// The templates Home shows (New Project already makes a blank one).
    public static var homeTemplates: [ProjectTemplate] { allCases.filter { $0 != .empty } }

    enum SketchTrack { case mono, stereo, labels }

    /// The tracks the template creates, for Home's small sketch.
    var trackSketch: [SketchTrack] {
        switch self {
        case .empty: [.mono]
        case .podcastMono: [.mono, .mono, .labels]
        case .podcastStereo: [.stereo, .stereo, .stereo, .labels]
        case .musicStereo48k: [.stereo]
        case .voiceOver: [.mono]
        case .restoration: [.stereo]
        }
    }

    public var title: String {
        switch self {
        case .empty: "Blank"
        case .podcastMono: "Podcast, two voices"
        case .podcastStereo: "Podcast with music"
        case .musicStereo48k: "Music"
        case .voiceOver: "Voice-over"
        case .restoration: "Repair a recording"
        }
    }

    public var subtitle: String {
        switch self {
        case .empty: "A blank project at your default sample rate."
        case .podcastMono: "Two voice tracks set up to sound clear, and a track for chapters."
        case .podcastStereo: "Host, guest and a music track, with chapters."
        case .musicStereo48k: "One stereo track. The ruler counts bars and beats."
        case .voiceOver: "One voice track set up to sound clear, ready to record."
        case .restoration: "One track that also shows the spectrogram, to find hums and clicks."
        }
    }

    public var systemImage: String {
        switch self {
        case .empty: "doc"
        case .podcastMono: "mic"
        case .podcastStereo: "person.2.wave.2"
        case .musicStereo48k: "music.note"
        case .voiceOver: "waveform.and.mic"
        case .restoration: "wand.and.stars"
        }
    }

    private static func fx(_ id: String, _ values: [String: Double] = [:]) -> EffectInstance? {
        guard let d = EffectRegistry.descriptor(id: id) else { return nil }
        var p = d.defaultParameters
        for (k, v) in values { p.set(k, v) }
        return EffectInstance(effectID: id, parameters: p)
    }

    /// Builds the initial project.
    @MainActor
    public func makeProject(settings: Preferences) -> Project {
        var p = Project(sampleRate: settings.quality.defaultSampleRate)
        p.sampleFormat = settings.quality.defaultSampleFormat
        p.tempo = settings.interface.defaultTempo
        p.timeSignature = TimeSignature(settings.interface.defaultTimeSignatureUpper, settings.interface.defaultTimeSignatureLower)
        p.viewState.timeFormat = settings.interface.timeFormat
        func audio(_ name: String, _ ch: Int, _ color: TrackColor) -> Track {
            var t = Track.audio(name: name, channels: ch, color: color)
            settings.applyNewTrackDefaults(to: &t)
            return t
        }
        switch self {
        case .empty:
            p.tracks = []
        case .podcastMono:
            var host = audio("Host", 1, .indigo)
            var guest = audio("Guest", 1, .teal)
            host.effects = [ProjectTemplate.fx("sonique.highPass", ["frequency": 80]), ProjectTemplate.fx("sonique.compressor")].compactMap { $0 }
            guest.effects = host.effects.map { var e = $0; e.id = UUID(); return e }
            p.tracks = [host, guest, .labels(name: "Chapters")]
            p.masterEffects = [ProjectTemplate.fx("sonique.limiter")].compactMap { $0 }
        case .podcastStereo:
            p.tracks = [audio("Host", 2, .indigo), audio("Guest", 2, .teal), audio("Music", 2, .orange), .labels(name: "Chapters")]
            p.masterEffects = [ProjectTemplate.fx("sonique.limiter")].compactMap { $0 }
        case .musicStereo48k:
            p.sampleRate = 48_000
            p.tracks = [audio("Stereo 1", 2, .indigo)]
            // The ruler counts bars and beats; snapping stays off, since a 120 BPM grid rarely fits an imported song (A-24).
            p.viewState.timeFormat = .beatsAndBars
        case .voiceOver:
            var vo = audio("Voice-over", 1, .indigo)
            vo.effects = [ProjectTemplate.fx("sonique.highPass", ["frequency": 70]), ProjectTemplate.fx("sonique.deEsser"), ProjectTemplate.fx("sonique.compressor")].compactMap { $0 }
            vo.isArmed = true
            p.tracks = [vo]
        case .restoration:
            var t = audio("Recording", 2, .purple)
            t.view.mode = .multiview
            t.height = 220
            p.tracks = [t]
        }
        return p
    }
}
