import SoniqueCore
import SwiftUI

// MARK: Transcribe

/// Tracks ▸ Transcribe…: speech in the chosen audio becomes markers, recognized on this Mac.
struct TranscribeSheet: View {
    @Bindable var model: DocumentModel
    @Environment(\.dismiss) private var dismiss
    @State private var locales: [Locale] = []
    @State private var locale: String = ""
    @State private var trackName = String(localized: "Transcript")
    @State private var status: String?
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @State private var loaded = false

    var body: some View {
        NoirSheet("Transcribe", systemImage: "text.bubble", width: .medium, primaryTitle: "Transcribe",
                  primaryDisabledReason: disabledReason,
                  cancel: {
                      task?.cancel()
                      dismiss()
                  }, primary: start) {
            NoirSection {
                NoirRow("Audio") { Text(sourceDescription).font(.body).foregroundStyle(Noir.ink2).multilineTextAlignment(.trailing).lineLimit(2) }
                if !loaded {
                    NoirRow("Language") { NoirProgressRing(fraction: nil) }
                } else if locales.isEmpty {
                    NoirRow("Language") { Text("Not available on this Mac").foregroundStyle(Noir.ink2) }
                } else {
                    NoirPicker("Language", selection: $locale) {
                        ForEach(locales, id: \.identifier) { l in
                            Text(Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier).tag(l.identifier)
                        }
                    }
                }
                NoirRow("Marker track") { TextField("Marker track name", text: $trackName).frame(maxWidth: 200) }
            }
            .disabled(task != nil)
            NoirNote("Each phrase becomes a marker you can edit, export as chapters or use to split the export. Speech is recognized on this Mac; the first time you use a language, macOS may download its speech files.")
            if let status {
                HStack(spacing: 8) {
                    NoirProgressRing(fraction: nil)
                    Text(status).font(.body).foregroundStyle(Noir.ink)
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Noir.warn).font(.body)
            }
        }
        .task {
            locales = await Transcription.supportedLocales()
            let preferred = await Transcription.defaultLocale()
            locale = preferred?.identifier ?? locales.first?.identifier ?? ""
            if !locales.contains(where: { $0.identifier == locale }) { locale = locales.first?.identifier ?? "" }
            loaded = true
        }
    }

    private var disabledReason: String? {
        if task != nil { return "Transcribing" }
        if loaded && locales.isEmpty { return "No speech languages on this Mac" }
        if trackName.trimmingCharacters(in: .whitespaces).isEmpty { return "Name the marker track" }
        return nil
    }

    private var sourceDescription: String {
        let tracks = model.transcriptionTracks
        let names = tracks.count == 1 ? "“\(tracks[0].name)”" : String(localized: "\(tracks.count) tracks mixed")
        let r = model.transcriptionRange
        let span = model.selection.isCursor ? String(localized: "whole project") : String(localized: "selection")
        return "\(names), \(span) (\(Duration.seconds(r.duration).formatted(.time(pattern: .hourMinuteSecond))))"
    }

    private func start() {
        error = nil
        let chosen = Locale(identifier: locale)
        let name = trackName.trimmingCharacters(in: .whitespaces)
        task = Task { @MainActor in
            defer { task = nil; status = nil }
            do {
                let count = try await model.transcribeToLabels(locale: chosen, trackName: name) { s in
                    Task { @MainActor in status = s }
                }
                if count == 0 {
                    error = String(localized: "No speech was found in this audio.")
                } else {
                    model.toast("Added \(count) markers.", style: .success)
                    dismiss()
                }
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
