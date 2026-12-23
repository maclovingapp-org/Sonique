import AVFoundation
import Foundation
import Speech
import SoniqueCore
import SoniqueIO

/// Tracks ▸ Transcribe to Labels: speech recognition on this Mac (SpeechAnalyzer), one label per phrase.
public enum Transcription {
    /// One recognised phrase, in seconds from the start of the transcribed audio.
    public struct Segment: Sendable, Hashable {
        public var start: Double
        public var end: Double
        public var text: String
    }

    public enum Failure: LocalizedError {
        case unavailable
        case unsupportedLanguage
        case nothingToTranscribe

        public var errorDescription: String? {
            switch self {
            case .unavailable: String(localized: "Speech recognition isn't available on this Mac.")
            case .unsupportedLanguage: String(localized: "This language can't be transcribed on this Mac.")
            case .nothingToTranscribe: String(localized: "There's no audio to transcribe.")
            }
        }
    }

    /// Languages this Mac can transcribe, sorted by name.
    public static func supportedLocales() async -> [Locale] {
        guard SpeechTranscriber.isAvailable else { return [] }
        let current = Locale.current
        return await SpeechTranscriber.supportedLocales.sorted {
            (current.localizedString(forIdentifier: $0.identifier) ?? $0.identifier) < (current.localizedString(forIdentifier: $1.identifier) ?? $1.identifier)
        }
    }

    /// The supported locale closest to the user's language.
    public static func defaultLocale() async -> Locale? {
        await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
    }

    /// Transcribes an audio file. `onStatus` reports what is happening (downloading the language, listening).
    public static func transcribe(file url: URL, locale: Locale, onStatus: @escaping @Sendable (String) -> Void) async throws -> [Segment] {
        guard SpeechTranscriber.isAvailable else { throw Failure.unavailable }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { throw Failure.unsupportedLanguage }
        let transcriber = SpeechTranscriber(locale: supported, preset: .transcription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            onStatus(String(localized: "Getting the language files…"))
            try await request.downloadAndInstall()
        }
        onStatus(String(localized: "Listening…"))
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let file = try AVAudioFile(forReading: url)
        let collector = Task {
            var segments: [Segment] = []
            for try await result in transcriber.results where result.isFinal {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let start = result.range.start.seconds
                let end = (result.range.start + result.range.duration).seconds
                segments.append(Segment(start: start.isFinite ? start : 0, end: end.isFinite ? end : start, text: text))
            }
            return segments
        }
        do {
            if let last = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            throw error
        }
        return try await collector.value
    }
}

extension DocumentModel {
    /// Audio tracks a transcription uses: the selected ones, or all of them.
    var transcriptionTracks: [Track] { selectedAudioTracks.isEmpty ? project.audioTracks : selectedAudioTracks }

    /// The time range a transcription uses: the selection, or the whole project.
    var transcriptionRange: TimeRange {
        selection.isCursor ? TimeRange(0, project.duration) : selection.range
    }

    /// Mixes the chosen tracks to a mono WAV, transcribes it and adds a label track. Returns the number of labels.
    func transcribeToLabels(locale: Locale, trackName: String, onStatus: @escaping @Sendable (String) -> Void) async throws -> Int {
        let tracks = transcriptionTracks
        let range = transcriptionRange
        guard !tracks.isEmpty, range.duration > 0 else { throw Transcription.Failure.nothingToTranscribe }
        let url = FileManager.default.temporaryDirectory.appending(path: "Sonique-Transcribe-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        var settings = ExportSettings(format: .wav, sampleRate: 16_000, channelCount: 1)
        settings.pcmFormat = .int16
        let job = ExportJob(project: project, store: store.blocks, range: range, trackIDs: Set(tracks.map(\.id)), settings: settings,
                            includeMasterEffects: false, normalize: true, trimSilence: false, metadata: ProjectMetadata(), chapters: [], url: url,
                            respectMuteSolo: false)
        // The chosen tracks are heard whatever Mute and Solo say, and Cancel reaches the first pass too (S-20).
        onStatus(String(localized: "Preparing the audio…"))
        let render = Task.detached(priority: .userInitiated) {
            try ExportRunner.run(job) { f in onStatus("Preparing the audio… \(Int((f * 100).rounded()))%") }
        }
        try await withTaskCancellationHandler { try await render.value } onCancel: { render.cancel() }
        try Task.checkCancellation()
        let segments = try await Transcription.transcribe(file: url, locale: locale, onStatus: onStatus)
        try Task.checkCancellation()
        guard !segments.isEmpty else { return 0 }
        let offset = range.start
        edit("Transcribe") { p, _ in
            var t = Track.labels(name: trackName)
            t.labels = segments.map { Label(start: offset + $0.start, end: offset + max($0.end, $0.start), text: $0.text) }
            p.tracks.append(t)
        }
        return segments.count
    }
}
