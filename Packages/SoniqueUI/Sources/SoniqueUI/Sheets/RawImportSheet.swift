import SoniqueCore
import SoniqueIO
import SwiftUI

/// File ▸ Import ▸ Raw Data…
struct RawImportSheet: View {
    @Bindable var model: DocumentModel
    let url: URL
    @State private var settings = RawImportSettings()

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NoirSheet("Import Raw Data", systemImage: "doc.badge.gearshape", caption: url.lastPathComponent, width: .medium, primaryTitle: "Import", primary: {
            run()
            dismiss()
        }) {
            NoirSection("Format") {
                NoirPicker("Encoding", selection: $settings.encoding) {
                    ForEach(RawImportSettings.Encoding.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                NoirPicker("Byte order", selection: $settings.byteOrder) {
                    Text("Little-endian").tag(RawImportSettings.ByteOrder.little)
                    Text("Big-endian").tag(RawImportSettings.ByteOrder.big)
                }
                NoirRow("Channels") { NoirNumberField("Channels", value: $settings.channelCount, in: 1...8, fieldWidth: 44) }
                NoirRow("Sample rate") { NoirNumberField("Sample rate", value: $settings.sampleRate, in: 1000...768_000, step: 1000, unit: "Hz", fieldWidth: 80) }
            }
            NoirSection("Range") {
                NoirRow("Start offset") { NoirNumberField("Start offset", value: $settings.startOffset, in: 0...Int.max / 2, unit: "bytes", fieldWidth: 80) }
                NoirRow("Amount to import") { NoirNumberField("Amount to import", value: $settings.amountPercent, in: 1...100, unit: "%", fieldWidth: 56) }
            }
        }
        .onAppear { settings = AudioImport.guessRawSettings(for: url) }
    }

    private func run() {
        let s = settings, u = url, store = model.store.blocks
        Task { @MainActor in
            do {
                // One progress path with a working Cancel for every import (S-27).
                let imported = try await model.runWithProgressAsync("Importing \(u.lastPathComponent)") {
                    try await AudioImport.importRaw(from: u, settings: s, store: store)
                }
                try Task.checkCancellation()
                model.edit("Import Raw Data") { p, sel in
                    var t = Track.audio(name: u.lastPathComponent, channels: imported.channels.count, color: .automatic(index: p.tracks.count))
                    t.clips = [Clip(name: u.lastPathComponent, start: sel.start, sampleRate: imported.sampleRate, channels: imported.channels)]
                    p.tracks.append(t)
                    sel.trackIDs = [t.id]
                }
            } catch is CancellationError {
                model.hints.show("Import canceled.")
            } catch { model.present(error) }
        }
    }
}
