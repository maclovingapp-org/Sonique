import Foundation
import SoniqueCore
import SoniqueIO

enum ExportPreset: String, CaseIterable {
    case quality, sharing, voice, custom

    var title: String {
        switch self {
        case .quality: "WAV · Best for editing"
        case .sharing: "MP3 · Easy to share"
        case .voice: "MP3 · Voice, smaller file"
        case .custom: "Custom settings"
        }
    }

    func settings(projectRate: Double) -> ExportSettings? {
        guard self != .custom else { return nil }
        let format: ExportFormat = self == .quality ? .wav : .mp3
        var s = ExportSettings.defaults(for: format)
        s.sampleRate = format.supportedSampleRates.isEmpty || format.supportedSampleRates.contains(projectRate) ? projectRate : 48_000
        s.channelCount = self == .voice ? 1 : 2
        s.pcmFormat = .int24
        s.mp3Mode = .cbr
        s.mp3Bitrate = self == .voice ? 128 : 192
        s.mp3ChannelMode = self == .voice ? .mono : .joint
        return s
    }
}

extension ExportScope {
    var title: String {
        switch self {
        case .project: "Entire project"
        case .selection: "Selected audio"
        case .tracks: "Selected tracks"
        }
    }
}

extension DocumentModel {
    func exportRange(for scope: ExportScope) -> TimeRange? {
        if scope == .selection { return selection.isCursor ? nil : selection.range }
        return TimeRange(0, exportTracks(for: scope).map(\.endTime).max() ?? 0)
    }

    func exportTracks(for scope: ExportScope) -> [Track] {
        switch scope {
        case .project: project.audioTracks
        case .selection: effectTargetTracks
        case .tracks: selectedAudioTracks
        }
    }

    func exportTrackIDs(for scope: ExportScope) -> Set<TrackID>? {
        scope == .project ? nil : Set(exportTracks(for: scope).map(\.id))
    }

    func exportUnavailableReason(for scope: ExportScope) -> String? {
        if isRecording { return "Stop recording before exporting." }
        if !hasAudioContent { return "Add audio or record something first." }
        if scope == .selection && selection.isCursor { return "Select a section of audio first." }
        let tracks = exportTracks(for: scope)
        if tracks.isEmpty { return "Select an audio track first." }
        let soloed = project.audioTracks.contains(where: \.isSoloed)
        let range = exportRange(for: scope) ?? TimeRange(0, project.duration)
        let audible = tracks.contains { t in
            !t.isMuted && (!soloed || t.isSoloed) && t.clips.contains { $0.range.overlaps(range) }
        }
        return audible ? nil : "No audible audio in this export. Check the selection, Mute, and Solo."
    }

    func exportDescription(for scope: ExportScope) -> String {
        let tracks = exportTracks(for: scope)
        let names = tracks.count == 1 ? tracks[0].name : "\(tracks.count) audio tracks"
        let duration = exportRange(for: scope)?.duration ?? project.duration
        return "\(names) · \(Self.durationLabel(duration)) · One audio file"
    }
}
