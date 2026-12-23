import Foundation
import SoniqueCore

extension DocumentModel {
    /// Empty template tracks still need a way to add their first audio.
    public var hasAudioContent: Bool {
        project.audioTracks.contains { $0.clips.contains { $0.duration > 0 } }
    }

    var showsGettingStarted: Bool { !hasAudioContent && !isRecording && hud == nil }

    var selectedAudioRangeHasContent: Bool {
        guard !selection.isCursor else { return false }
        return effectTargetTracks.filter { !$0.isLocked }.contains { track in
            track.clips.contains { !$0.isLocked && $0.range.overlaps(selection.range) }
        }
    }

    var canSplitAudio: Bool {
        effectTargetTracks.filter { !$0.isLocked }.contains { track in
            track.clips.contains { clip in
                !clip.isLocked && [selection.start, selection.end].contains { $0 > clip.start && $0 < clip.end }
            }
        }
    }

    var effectAudioUnavailableReason: String? {
        guard let range = effectRange else { return "Drag across a waveform or choose Select All first." }
        guard effectTargetTracks.contains(where: { !$0.isLocked && $0.clips.contains { !$0.isLocked && $0.range.overlaps(range) } }) else {
            return "Choose audio in this time range, and unlock its track and clips."
        }
        return nil
    }

    var effectPreviewTrack: Track? {
        guard let range = effectRange else { return nil }
        return effectTargetTracks.first { !$0.isLocked && $0.clips.contains { !$0.isLocked && $0.range.overlaps(range) } }
    }

    var effectTargetDescription: String {
        let tracks = effectTargetTracks
        let names: String
        if tracks.isEmpty {
            names = project.tracks.first { selection.trackIDs.contains($0.id) }.map { "\($0.name) (no audio track selected)" } ?? "no audio track selected"
        } else {
            names = tracks.count == 1 ? tracks[0].name : "\(tracks.count) audio tracks"
        }
        if selection.isCursor { return "Entire audio · \(names)" }
        return "\(Self.durationLabel(selection.duration)) selected · \(names)"
    }

    var selectionSummary: String {
        if isRecording { return "Recording · Press Stop to finish" }
        if !hasAudioContent { return "Add audio or start a recording" }
        if hasSelection { return effectTargetDescription }
        return "Drag across a waveform to select audio"
    }

    var editingHint: String {
        if isRecording { return "Recording to this track. R or Space stops" }
        if !hasAudioContent { return "Add audio to edit, or press Record" }
        if timeline.effectiveTool != .selection { return timeline.effectiveTool.instruction }
        if hasSelection { return "Selection ready · Play to listen" }
        return "Drag to select · Drag a clip title to move it"
    }

    static func durationLabel(_ seconds: Double) -> String {
        seconds < 60 ? String(format: "%.2f s", seconds) : Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }

    /// Clear all selection types together, while keeping the cursor and track focus.
    func clearAudioSelection() {
        select { _, s in
            s.setCursor(s.start)
            s.clipIDs = []
            s.labelIDs = []
            s.clearSpectral()
        }
    }
}
