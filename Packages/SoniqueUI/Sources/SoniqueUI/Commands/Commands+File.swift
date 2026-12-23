import AppKit
import SoniqueCore

extension CommandRegistry {
    func registerFileCommands() {
        let c = "File"
        app("file.new", "New Project", c, image: "doc.badge.plus") { $0.app.host?.newDocument(template: nil, startRecording: false) }
        app("file.newRecord", "New Recording", c, image: "record.circle") { $0.app.host?.newDocument(template: nil, startRecording: true) }
        app("file.home", "Home", c, image: "house") { $0.app.host?.showHome() }
        app("file.open", "Open…", c, image: "folder") { $0.app.host?.openDocumentPanel() }
        app("file.close", "Close", c) { _ in CommandRegistry.sendAction(#selector(NSWindow.performClose(_:))) }
        doc("file.save", "Save", c, image: "square.and.arrow.down") { _ in CommandRegistry.sendAction(#selector(NSDocument.save(_:))) }
        doc("file.saveAs", "Save As…", c) { _ in CommandRegistry.sendAction(#selector(NSDocument.saveAs(_:))) }
        doc("file.duplicateProject", "Duplicate", c) { _ in CommandRegistry.sendAction(#selector(NSDocument.duplicate(_:))) }
        doc("file.revert", "Last Saved Version", c, enabled: { $0.fileURL != nil }) { _ in CommandRegistry.sendAction(#selector(NSDocument.revertToSaved(_:))) }
        doc("file.browseVersions", "Browse All Versions…", c, enabled: { $0.fileURL != nil }) { _ in CommandRegistry.sendAction(#selector(NSDocument.browseVersions(_:))) }
        doc("file.importAudio", "Add Audio…", c, image: "square.and.arrow.down.on.square") { $0.showImportPanel(kind: .audio) }
        doc("file.importLabels", "Import Markers…", c) { $0.showImportPanel(kind: .labels) }
        doc("file.importRaw", "Import Raw Data…", c) { $0.showImportPanel(kind: .raw) }
        doc("file.importSampleData", "Import Sample Data…", c) { $0.showImportPanel(kind: .sampleData) }
        doc("file.importAudacity", "Import Audacity Project…", c) { $0.showImportPanel(kind: .audacityProject) }
        doc("file.exportAudio", "Export Audio…", c, image: "square.and.arrow.up", enabled: { $0.hasAudioContent }, reason: { _ in "Add some audio first" }) { $0.sheet = .export(.project) }
        doc("file.exportSelection", "Export Selection…", c, enabled: { $0.selectedAudioRangeHasContent }, reason: { _ in "Choose Range and drag across the audio first" }) { $0.sheet = .export(.selection) }
        doc("file.exportTracks", "Export Selected Tracks…", c, enabled: { !$0.selectedAudioTracks.isEmpty }, reason: { _ in "Select a track first" }) { $0.sheet = .export(.tracks) }
        doc("file.exportMultiple", "Export Multiple…", c, enabled: { $0.hasAudioContent }, reason: { _ in "Add some audio first" }) { $0.sheet = .exportMultiple }
        doc("file.exportLabels", "Export Markers…", c, enabled: { $0.project.tracks.contains { $0.kind == .label && !$0.labels.isEmpty } }) { $0.exportLabelsPanel() }
        doc("file.exportChapters", "Export Markers as Chapters…", c, enabled: { $0.project.tracks.contains { $0.kind == .label && !$0.labels.isEmpty } }) { $0.exportChaptersPanel() }
        doc("file.exportAndShare", "Share…", c, image: "square.and.arrow.up.circle", enabled: { $0.hasAudioContent }, reason: { _ in "Add some audio first" }) { $0.exportAndShare() }
        doc("file.metadata", "File Details…", c, image: "info.circle") { $0.sheet = .metadata }
        doc("file.compact", "Clear Undo History…", c, image: "archivebox", enabled: { $0.store.canUndo || $0.store.canRedo }) { $0.clearUndoHistory() }
        doc("file.revealInFinder", "Show in Finder", c, enabled: { $0.fileURL != nil }) { d in
            if let u = d.fileURL { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        }
    }
}
