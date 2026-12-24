import AppKit
import os
import SoniqueCore
import SoniqueUI
import Synchronization
import UniformTypeIdentifiers

/// The `.sonique` document. Owns the per-document block store working directory and the
/// `DocumentModel`; reads packages in place and writes them by cloning blocks.
final class SoniqueDocument: NSDocument {
    private(set) var model: DocumentModel?
    private let workingDirectory: URL
    private var created = Date()
    private static let log = Logger(subsystem: "com.macloving.sonique", category: "Document")

    /// Everything a background save needs, captured on the main thread.
    private struct SaveSnapshot: Sendable {
        var project: Project
        var history: UndoHistory
        var store: BlockStore
        var created: Date
        var thumbnail: Data?
    }

    private let pendingSave = Mutex<SaveSnapshot?>(nil)
    /// The open project's audio, reachable from `fileURL`, which AppKit may set on any thread.
    private let openBlocks = Mutex<BlockStore?>(nil)

    override init() {
        workingDirectory = SoniqueDocument.makeWorkingDirectory()
        super.init()
        hasUndoManager = false
    }

    /// New untitled document (File ▸ New / Home).
    convenience init(type typeName: String) throws {
        self.init()
        fileType = typeName
        let controller = NSDocumentController.shared as? SoniqueDocumentController
        let template = controller?.pendingTemplate ?? .empty
        let project = template.makeProject(settings: AppSettings.shared.prefs)
        try installModel(project: project, history: nil)
    }

    static func makeWorkingDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return base.appending(path: "Sonique/Working/\(UUID().uuidString)")
    }

    private func installModel(project: Project, history: UndoHistory?) throws {
        let blocks = try BlockStore(workingDirectory: workingDirectory)
        if let url = fileURL { blocks.addReadRoot(url) }
        openBlocks.withLock { $0 = blocks }
        let store = ProjectStore(project: project, blocks: blocks, history: history)
        if let model {
            model.replaceProject(store: store)
        } else {
            // Hosted unit tests never touch the audio hardware.
            model = DocumentModel(store: store, startEngine: !AppDelegate.isHostingTests)
        }
        model?.onEdited = { [weak self] in self?.updateChangeCount(.changeDone) }
        model?.onRename = { [weak self] name in self?.renameFile(to: name) }
        model?.fileURL = fileURL
        model?.displayName = displayName
    }

    /// The package's audio blocks are read in place, so a rename or move (here or in Finder) has to be
    /// followed at once: anything not yet loaded would otherwise play as silence until the next save.
    nonisolated override var fileURL: URL? {
        didSet {
            guard let fileURL, fileURL != oldValue else { return }
            openBlocks.withLock { $0 }?.addReadRoot(fileURL)
        }
    }

    override class var autosavesInPlace: Bool { true }
    override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { false }

    /// Home closes whenever a project window shows, however it was opened (A-15).
    override func showWindows() {
        super.showWindows()
        (NSApp.delegate as? AppDelegate)?.closeHome()
    }

    override func makeWindowControllers() {
        guard let model else { return }
        model.displayName = displayName
        let wc = ProjectWindowController(model: model)
        addWindowController(wc)
    }

    // MARK: Reading

    nonisolated override func read(from url: URL, ofType typeName: String) throws {
        let loaded = try ProjectPackage.read(from: url)
        try MainActor.assumeIsolated {
            if let m = loaded.manifest { created = m.created }
            try installModel(project: loaded.project, history: loaded.history)
            model?.store.blocks.addReadRoot(url)
        }
    }

    // MARK: Writing

    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType, completionHandler: @escaping ((any Error)?) -> Void) {
        let savingModel = model
        var checkpoint: DocumentModel.SaveCheckpoint?
        if let model {
            checkpoint = model.saveCheckpoint()
            let snap = makeSnapshot(of: model)
            pendingSave.withLock { $0 = snap }
        }
        super.save(to: url, ofType: typeName, for: saveOperation) { [weak self] error in
            if error == nil, let self {
                self.model?.fileURL = self.fileURL
                self.model?.displayName = self.displayName
                if let u = self.fileURL { self.model?.store.blocks.addReadRoot(u) }
                if self.model === savingModel, let checkpoint { self.model?.didSave(checkpoint) }
                if saveOperation == .saveOperation || saveOperation == .saveAsOperation || saveOperation == .saveToOperation {
                    self.model?.hints.show("SAVED")
                }
            }
            completionHandler(error)
        }
    }

    private func makeSnapshot(of model: DocumentModel) -> SaveSnapshot {
        model.captureViewState()
        var project = model.project
        if model.store.isPreviewing {
            // An autosave in the middle of an import or a drag writes the last recorded state, not half a clip.
            project = model.store.history.currentEntry.project
            project.viewState = model.project.viewState
        }
        return SaveSnapshot(project: project, history: model.store.history, store: model.store.blocks, created: created, thumbnail: model.thumbnailPNG())
    }

    nonisolated override func canAsynchronouslyWrite(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType) -> Bool { true }

    nonisolated override func write(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType, originalContentsURL absoluteOriginalContentsURL: URL?) throws {
        // AppKit also writes without going through `save` (Duplicate): on the main thread, always write the
        // project as it is now, never the state of the last save.
        let current: SaveSnapshot? = Thread.isMainThread ? MainActor.assumeIsolated { model.map { makeSnapshot(of: $0) } } : nil
        guard let snap = current ?? pendingSave.withLock({ $0 }) else { throw CocoaError(.fileWriteUnknown) }
        unblockUserInteraction()
        if let original = absoluteOriginalContentsURL { snap.store.addReadRoot(original) }
        let info = Bundle.main.infoDictionary ?? [:]
        let manifest = ProjectManifest(
            project: snap.project,
            appVersion: info["CFBundleShortVersionString"] as? String ?? "1.0",
            appBuild: info["CFBundleVersion"] as? String ?? "1",
            created: snap.created)
        try ProjectPackage.write(project: snap.project, history: snap.history, thumbnailPNG: snap.thumbnail, store: snap.store, to: url, manifest: manifest)
    }

    /// A recording in progress is stopped and kept before the close question is asked (A-01).
    override func canClose(withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        if model?.prepareToClose() == true { updateChangeCount(.changeDone) }
        super.canClose(withDelegate: delegate, shouldClose: shouldCloseSelector, contextInfo: contextInfo)
    }

    /// Renames the saved package in place (the title bar's name, C-23).
    private func renameFile(to name: String) {
        guard let url = fileURL else { return }
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let target = url.deletingLastPathComponent().appending(path: safe).appendingPathExtension(url.pathExtension)
        move(to: target) { [weak self] error in
            if let error { self?.presentError(error); return }
            self?.model?.displayName = self?.displayName ?? name
            self?.model?.fileURL = self?.fileURL
        }
    }

    /// The folder that holds this document's audio while it is open (recording recovery skips it).
    var workingFolder: URL { workingDirectory }

    override func close() {
        model?.documentWillClose()
        super.close()
        try? FileManager.default.removeItem(at: workingDirectory)
    }
}
