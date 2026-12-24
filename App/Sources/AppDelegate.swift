import AppKit
import MaclovingKit
import MaclovingOnboarding
import SoniqueAudio
import SoniqueCore
import SoniqueUI

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, AppHost {
    /// Macloving: Sparkle updates from macloving.app and the shared About window. Sonique is free.
    private var macloving: Macloving?
    private lazy var home = HomeWindowController()
    private lazy var settingsWindow = SettingsWindowController()
    private lazy var helpWindow = HelpWindowController()

    /// Hosted unit tests run inside Sonique: no windows, no updater, no onboarding.
    static let isHostingTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    static func main() {
        let app = NSApplication.shared
        // Hosting tests: no Dock icon and never activated, so tests don't disturb the desktop.
        if isHostingTests { app.setActivationPolicy(.prohibited) }
        let delegate = AppDelegate()
        app.delegate = delegate
        _ = SoniqueDocumentController()
        app.run()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        AppController.shared.host = self
        AppearanceController.shared.start()
        MainMenuBuilder.install()
        NSApp.servicesProvider = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Self.isHostingTests else { return }
        macloving = Macloving(appSlug: "sonique")
        removeLeftoverFiles()
        let settings = AppSettings.shared
        let skip = settings.prefs.onboardingCompleted || ProcessInfo.processInfo.arguments.contains("-SkipOnboarding")
        if skip || !MaclovingOnboarding.showIfNeeded(pages: SoniqueOnboarding.pages, onFinish: { [weak self] _ in self?.onboardingFinished() }) {
            offerRecordingRecovery()
            if NSDocumentController.shared.documents.isEmpty { showStartWindow() }
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    /// Quitting while recording stops every recording and keeps the takes, so the save question covers
    /// them (A-01).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for doc in NSDocumentController.shared.documents.compactMap({ $0 as? SoniqueDocument }) where doc.model?.prepareToClose() == true {
            doc.updateChangeCount(.changeDone)
        }
        return .terminateNow
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showHome() }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(MenuDispatcher.shared.item(for: "file.new"))
        menu.addItem(MenuDispatcher.shared.item(for: "file.newRecord"))
        let recents = recentDocumentURLs().prefix(5)
        if !recents.isEmpty { menu.addItem(.separator()) }
        for url in recents {
            let item = NSMenuItem(title: url.deletingPathExtension().lastPathComponent, action: #selector(openRecentFromDock(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            menu.addItem(item)
        }
        return menu
    }

    @objc private func openRecentFromDock(_ sender: NSMenuItem) {
        if let u = sender.representedObject as? URL { open(urls: [u]) }
    }

    /// Services ▸ Open in Sonique.
    @objc func openInSonique(_ pboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        open(urls: urls)
    }

    // MARK: AppHost

    func newDocument(template: ProjectTemplate?, startRecording: Bool) {
        guard let controller = NSDocumentController.shared as? SoniqueDocumentController else { return }
        if controller.newProject(template: template, startRecording: startRecording) != nil { home.close() }
    }

    func openDocumentPanel() {
        NSDocumentController.shared.openDocument(nil)
    }

    func open(urls: [URL]) {
        // Several audio files opened together become one project (A-04); projects open on their own.
        let audio = urls.filter { $0.pathExtension.lowercased() != "sonique" }
        if audio.count > 1, let controller = NSDocumentController.shared as? SoniqueDocumentController {
            controller.openAudio(audio) { [weak self] doc, _, _ in if doc != nil { self?.home.close() } }
        }
        for url in (audio.count > 1 ? urls.filter { $0.pathExtension.lowercased() == "sonique" } : urls) {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { [weak self] doc, _, error in
                if let error { NSApp.presentError(error) }
                // Home closes only once something actually opened.
                if doc != nil { self?.home.close() }
            }
        }
    }

    func showHome() { home.show() }
    func closeHome() { home.close() }

    func showSettings(pane: SettingsPane?) { settingsWindow.show(pane: pane) }

    /// Help › Welcome to Sonique.
    func showOnboarding() {
        MaclovingOnboarding.show(pages: SoniqueOnboarding.pages, onFinish: { [weak self] _ in self?.onboardingFinished() })
    }

    /// Recordings left behind by a crash or power cut are offered back at launch (A-02).
    private func offerRecordingRecovery() {
        let base = SoniqueDocument.makeWorkingDirectory().deletingLastPathComponent()
        let owned = Set(NSDocumentController.shared.documents.compactMap { ($0 as? SoniqueDocument)?.workingFolder })
        for found in RecoverableRecording.scan(workingBase: base, excluding: owned) {
            let alert = NSAlert()
            alert.messageText = String(localized: "Sonique found a recording that was not saved")
            let length = Duration.seconds(found.journal.duration).formatted(.time(pattern: .hourMinuteSecond))
            alert.informativeText = String(localized: "It was recorded on \(found.date.formatted(date: .abbreviated, time: .shortened)) and is \(length) long.")
            alert.addButton(withTitle: String(localized: "Recover"))
            alert.addButton(withTitle: String(localized: "Delete"))
            if alert.runModal() == .alertFirstButtonReturn {
                guard let controller = NSDocumentController.shared as? SoniqueDocumentController,
                      let doc = controller.newProject(template: nil, startRecording: false), let model = doc.model else { continue }
                do {
                    try model.recoverRecording(found)
                    home.close()
                } catch {
                    NSApp.presentError(error)
                    continue
                }
            }
            do { try found.resolve() } catch { NSApp.presentError(error) }
        }
    }

    /// Quitting with a project open, or a crash, leaves its working audio behind; it can be gigabytes. Projects
    /// keep their own copy, and recordings that can still be recovered are left alone.
    private func removeLeftoverFiles() {
        guard let id = Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id).count <= 1,
              let launch = NSRunningApplication.current.launchDate else { return }
        let working = SoniqueDocument.makeWorkingDirectory().deletingLastPathComponent()
        Task.detached(priority: .utility) {
            LeftoverFiles.remove(workingBase: working, temporary: FileManager.default.temporaryDirectory, before: launch)
        }
    }

    private func onboardingFinished() {
        AppSettings.shared.prefs.onboardingCompleted = true
        offerRecordingRecovery()
        if NSDocumentController.shared.documents.isEmpty { showStartWindow() }
    }

    /// The shared Macloving About window (icon, name, version, copyright, links; never a build number).
    func showAbout() { MaclovingAbout.show() }

    func showHelpDocument(_ doc: HelpDocument) { helpWindow.show(document: doc) }

    /// After launch with nothing to reopen: Home, or an untitled project when Home is turned off.
    private func showStartWindow() {
        if AppSettings.shared.prefs.interface.showHomeOnLaunch {
            showHome()
        } else {
            newDocument(template: nil, startRecording: false)
        }
    }

    func checkForUpdates() { macloving?.updates.checkForUpdates() }

    var automaticallyChecksForUpdates: Bool {
        get { macloving?.updates.controller.updater.automaticallyChecksForUpdates ?? false }
        set { macloving?.updates.controller.updater.automaticallyChecksForUpdates = newValue }
    }

    var updateCheckInterval: TimeInterval {
        get { macloving?.updates.controller.updater.updateCheckInterval ?? 86_400 }
        set { macloving?.updates.controller.updater.updateCheckInterval = newValue }
    }

    var receivesBetaUpdates: Bool {
        get { macloving?.updates.betaUpdates ?? false }
        set { macloving?.updates.betaUpdates = newValue }
    }

    var updaterStatus: UpdaterStatus {
        let updater = macloving?.updates.controller.updater
        return UpdaterStatus(isConfigured: macloving != nil, canCheck: updater?.canCheckForUpdates ?? false,
                             lastCheck: updater?.lastUpdateCheckDate, feedURL: "https://macloving.app/api/v1/apps/sonique/appcast.xml")
    }

    func currentDocumentModel() -> DocumentModel? {
        (NSDocumentController.shared.currentDocument as? SoniqueDocument)?.model
            ?? (NSApp.mainWindow?.windowController?.document as? SoniqueDocument)?.model
            ?? (NSApp.orderedDocuments.first as? SoniqueDocument)?.model
            ?? (NSDocumentController.shared.documents.first as? SoniqueDocument)?.model
    }

    func allDocumentModels() -> [DocumentModel] {
        NSDocumentController.shared.documents.compactMap { ($0 as? SoniqueDocument)?.model }
    }

    func recentDocumentURLs() -> [URL] { NSDocumentController.shared.recentDocumentURLs }

    func clearRecentDocuments() { NSDocumentController.shared.clearRecentDocuments(nil) }

    func openDocument(_ url: URL) async throws -> DocumentModel {
        let doc: NSDocument = try await withCheckedThrowingContinuation { cont in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { doc, _, error in
                if let doc { cont.resume(returning: doc) } else { cont.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
        guard let model = (doc as? SoniqueDocument)?.model else { throw CocoaError(.fileReadCorruptFile) }
        await model.pendingImport?.value
        return model
    }

    func makeNewDocument() -> DocumentModel? {
        let model = (NSDocumentController.shared as? SoniqueDocumentController)?.newProject(template: .empty, startRecording: false)?.model
        if model != nil { home.close() }
        return model
    }
}
