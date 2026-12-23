import AppKit
import SoniqueCore
import SoniqueIO

extension DocumentModel {
    private var allLabels: [MarkerLabel] {
        project.tracks.filter { $0.kind == .label }.flatMap(\.labels).sorted { $0.start < $1.start }
    }

    /// File ▸ Export ▸ Export Labels… (Audacity-compatible text).
    public func exportLabelsPanel() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(displayName) Markers.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try LabelFile.export(allLabels).write(to: url, atomically: true, encoding: .utf8)
            toast("Exported \(allLabels.count) markers.", style: .success)
        } catch { present(error) }
    }

    /// File ▸ Export ▸ Export Chapters (JSON) — Podcasting 2.0 chapters.
    public func exportChaptersPanel() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(displayName) Chapters.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let chapters = ChapterMark.fromLabels(allLabels, duration: project.duration)
            try ChapterExport.podcastJSON(chapters, title: project.metadata.title.isEmpty ? displayName : project.metadata.title).write(to: url, options: .atomic)
            toast("Exported \(chapters.count) chapters.", style: .success)
        } catch { present(error) }
    }
}
