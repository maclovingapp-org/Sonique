import AppKit
import SoniqueCore
import SoniqueUI
import UniformTypeIdentifiers

/// Routes File ▸ New with templates, and opens plain audio / Audacity files by importing them
/// into a new untitled project.
final class SoniqueDocumentController: NSDocumentController {
    static let projectType = "com.macloving.sonique.project"
    var pendingTemplate: ProjectTemplate?

    override var defaultType: String? { SoniqueDocumentController.projectType }

    override func documentClass(forType typeName: String) -> AnyClass? { SoniqueDocument.self }

    @discardableResult
    func newProject(template: ProjectTemplate?, startRecording: Bool) -> SoniqueDocument? {
        pendingTemplate = template
        defer { pendingTemplate = nil }
        do {
            let doc = try makeUntitledDocument(ofType: SoniqueDocumentController.projectType)
            addDocument(doc)
            doc.makeWindowControllers()
            doc.showWindows()
            if startRecording, let model = (doc as? SoniqueDocument)?.model {
                model.newRecording()
            }
            return doc as? SoniqueDocument
        } catch {
            presentError(error)
            return nil
        }
    }

    private func isProject(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "sonique"
    }

    override func openDocument(withContentsOf url: URL, display displayDocument: Bool, completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        guard !isProject(url) else {
            super.openDocument(withContentsOf: url, display: displayDocument, completionHandler: completionHandler)
            return
        }
        openAudio([url], display: displayDocument, completionHandler: completionHandler)
    }

    /// Audio files or an Audacity project: one new project named after the first file, holding all of them
    /// (A-04). A file Sonique can't read makes no project at all (A-05).
    func openAudio(_ urls: [URL], display: Bool = true, completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        let readable = urls.filter { url in
            guard let problem = DocumentModel.openProblem(for: url) else { return true }
            let alert = NSAlert()
            alert.messageText = String(localized: "Sonique can't open “\(url.lastPathComponent)”")
            alert.informativeText = problem
            alert.addButton(withTitle: String(localized: "OK"))
            alert.runModal()
            return false
        }
        guard let first = readable.first else {
            completionHandler(nil, false, nil)
            return
        }
        do {
            let doc = try makeUntitledDocument(ofType: SoniqueDocumentController.projectType)
            // The project is named after the file it was made from (A-18).
            doc.displayName = first.deletingPathExtension().lastPathComponent
            addDocument(doc)
            doc.makeWindowControllers()
            if display { doc.showWindows() }
            if let model = (doc as? SoniqueDocument)?.model {
                model.displayName = doc.displayName
                if readable.count == 1 { model.openExternalFile(first) } else { model.openExternalFiles(readable) }
                // Recent lists the file only once it has actually opened (A-05).
                let task = model.pendingImport
                Task { @MainActor in
                    await task?.value
                    if model.hasAudioContent { for u in readable { self.noteNewRecentDocumentURL(u) } }
                }
            }
            completionHandler(doc, false, nil)
        } catch {
            completionHandler(nil, false, error)
        }
    }
}
