import Foundation
import SoniqueDSP

/// One task in Help › How To (A-12): a title, two or three sentences with the exact control names, and the
/// names it quotes, so a test can check that each one exists in the interface.
public struct HowToTopic: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let text: String
    /// Control names the text quotes (keys, menu items, panels).
    public let controls: [String]
}

/// The task topics, in the order people need them. Command names come from the registry, so they always
/// match the menus; shortcuts come from the current keymap.
@MainActor
public enum HowTo {
    static func t(_ id: CommandID) -> String { CommandRegistry.title(id) }
    static func k(_ id: CommandID) -> String { ConsoleShortcuts.display(id).map { " (\($0))" } ?? "" }
    /// An effect's name as the Effects list shows it.
    static func fx(_ id: String, _ fallback: String) -> String { EffectRegistry.descriptor(id: id)?.name ?? fallback }

    public static var topics: [HowToTopic] {
        [
            HowToTopic(id: "record", title: "Record a voice", systemImage: "record.circle",
                       text: "Choose New Recording on the Home screen: Audio Setup shows your microphone and its level. Press Start Recording, talk, then press RECORD\(k("transport.record")) again to stop. The take is kept and selected.",
                       controls: ["New Recording", "Audio Setup", "Start Recording", "Record"]),
            HowToTopic(id: "open", title: "Open and trim a file", systemImage: "folder",
                       text: "Choose Open File… on the Home screen, or drag the file onto Sonique: it opens as a project named after the file. Drag across the part you want to keep and press TRIM\(k("edit.trim")); everything else on that track goes.",
                       controls: ["Open File…", "Trim"]),
            HowToTopic(id: "mistake", title: "Remove a mistake", systemImage: "scissors",
                       text: "Choose Range above the timeline, then drag across the mistake in the waveform. Start and End show what is selected. Press DELETE\(k("edit.delete")): the audio after it moves left to close the gap. Undo\(k("edit.undo")) brings it back.",
                       controls: ["Delete", "Undo"]),
            HowToTopic(id: "gap", title: "Close or keep the gap", systemImage: "arrow.left.and.right",
                       text: "DELETE closes the gap. To leave silence instead, choose \(t("edit.silence")) from the menu beside DELETE. Settings › Editing › When you delete audio decides what DELETE does.",
                       controls: ["Delete", t("edit.silence"), "When you delete audio"]),
            HowToTopic(id: "move", title: "Move and join clips", systemImage: "rectangle.split.3x1",
                       text: "Drag a clip by its name bar to move it. To cut one clip in two, put the playhead inside it and press SPLIT\(k("edit.split")). To make two clips side by side one, drag across both and choose \(t("edit.join"))\(k("edit.join")).",
                       controls: ["Split", t("edit.join")]),
            HowToTopic(id: "louder", title: "Make it louder or even", systemImage: "speaker.wave.3",
                       text: "Select the audio, press EFFECTS and choose \(t("fx.sonique.amplify").replacingOccurrences(of: "…", with: "")) to change it by a set amount, or \(fx("sonique.compressor", "Compressor")) to even out loud and quiet parts. Preview before you press Apply.",
                       controls: ["Effects", fx("sonique.compressor", "Compressor"), "Apply"]),
            HowToTopic(id: "noise", title: "Reduce background noise", systemImage: "waveform.badge.minus",
                       text: "Select the speech, press EFFECTS and choose \(fx("sonique.noiseSuppression", "Noise Suppression")); Preview, then Apply. For a steady hum, use \(fx("sonique.noiseReduction", "Noise Reduction")): it learns the noise from a few seconds of it first.",
                       controls: ["Effects", fx("sonique.noiseSuppression", "Noise Suppression"), fx("sonique.noiseReduction", "Noise Reduction"), "Preview", "Apply"]),
            HowToTopic(id: "music", title: "Add music under a voice", systemImage: "music.note",
                       text: "Press Add Audio and choose the music: it goes on its own track. Turn its Volume knob down to about −12 dB, and use FADE OUT on its last seconds. Open the Mixer to compare the two.",
                       controls: ["Add Audio", "Volume", "Fade Out", "Mixer"]),
            HowToTopic(id: "chapters", title: "Mark chapters", systemImage: "flag",
                       text: "Press Add Marker\(k("edit.addLabelAtPlayback")) where a chapter starts, or select its span first. Name markers in the Markers panel. Export writes them as chapters in formats that have them.",
                       controls: ["Add Marker", "Markers", "Export"]),
            HowToTopic(id: "loudness", title: "Check the loudness", systemImage: "gauge.with.dots.needle.67percent",
                       text: "Open More › Loudness and press Measure Whole Project. It says whether the episode is on target, for example −16 LUFS for podcasts; Match to Target moves the Master volume.",
                       controls: ["More", "Loudness", "Measure Whole Project", "Match to Target"]),
            HowToTopic(id: "save", title: "Save a project", systemImage: "square.and.arrow.down",
                       text: "\(t("file.save"))\(k("file.save")) keeps everything, tracks and edits, as a Sonique project you can open again. It is not an audio file: use Export for that.",
                       controls: [t("file.save"), "Export"]),
            HowToTopic(id: "export", title: "Export an episode", systemImage: "square.and.arrow.up",
                       text: "Press EXPORT at the top right\(k("file.exportAudio")). Choose Save as: MP3 to share or WAV for the best quality, then Export… and a place. A banner says when it is done, with Show in Finder.",
                       controls: ["Export", "Save as", "Export…", "Show in Finder"]),
            HowToTopic(id: "undo", title: "Undo and history", systemImage: "arrow.uturn.backward",
                       text: "Undo\(k("edit.undo")) and Redo\(k("edit.redo")) step through every change. More › History lists them all; click one to go back to it.",
                       controls: ["Undo", "Redo", "More", "History"]),
        ]
    }

    /// Topics whose title or text match `query`.
    public static func matching(_ query: String) -> [HowToTopic] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return topics }
        return topics.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.text.localizedCaseInsensitiveContains(q) }
    }
}
