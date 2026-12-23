import AppKit
import OSLog
import SoniqueAudio

/// Help › Save a Diagnostics Report…: writes a report (versions, audio devices, settings and recent log
/// lines; never audio) where the user chooses, then says where to send it (A-27).
@MainActor
public enum Diagnostics {
    /// Extra sections contributed by other subsystems. The audio device list is always included.
    public static var providers: [(title: String, text: @MainActor () -> String)] = [("Audio devices", { deviceList() })]

    /// Every audio device: name, inputs and outputs, sample rate, and which ones are the system's.
    static func deviceList() -> String {
        let devices = AudioHardware.devices()
        guard !devices.isEmpty else { return "No audio devices found." }
        return devices.map { d in
            var flags: [String] = []
            if d.isDefaultInput { flags.append("system input") }
            if d.isDefaultOutput { flags.append("system output") }
            return "\(d.name) (\(d.manufacturer)): \(d.inputChannels) in, \(d.outputChannels) out, \(Int(d.nominalSampleRate)) Hz" + (flags.isEmpty ? "" : " [" + flags.joined(separator: ", ") + "]")
        }.joined(separator: "\n")
    }

    /// The report's text.
    static func reportText() -> String {
        var text = "# System\n" + systemSummary() + "\n\n"
        for p in providers { text += "# \(p.title)\n\(p.text())\n\n" }
        if let prefs = try? JSONEncoder().encode(AppSettings.shared.prefs), let s = String(data: prefs, encoding: .utf8) {
            text += "# Settings\n\(s)\n\n"
        }
        return text + "# Recent log (last hour)\n" + recentLogs()
    }

    public static func systemSummary() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let v = info["CFBundleShortVersionString"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        var cpu = [CChar](repeating: 0, count: 256)
        var size = cpu.count
        sysctlbyname("machdep.cpu.brand_string", &cpu, &size, nil, 0)
        let cpuName = cpu.withUnsafeBufferPointer { buf in String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
        return """
        Sonique \(v)
        macOS \(os)
        CPU \(cpuName), \(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) GB RAM
        """
    }

    public static func createBundle() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Sonique Diagnostics \(Date().formatted(.iso8601.year().month().day())).txt"
        panel.allowedContentTypes = [.plainText]
        panel.message = String(localized: "The report contains versions, your audio device list, settings and recent log lines. It never contains audio.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try reportText().write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSApp.presentError(error)
            return
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Report saved")
        alert.informativeText = String(localized: "Attach it to a message at macloving.app/support. It never contains audio.")
        alert.addButton(withTitle: String(localized: "Open Support Page"))
        alert.addButton(withTitle: String(localized: "Show in Finder"))
        alert.addButton(withTitle: String(localized: "Done"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if let support = URL(string: "https://macloving.app/support") { NSWorkspace.shared.open(support) }
        case .alertSecondButtonReturn:
            NSWorkspace.shared.activateFileViewerSelecting([url])
        default: break
        }
    }

    static func recentLogs() -> String {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return "(log store unavailable)\n" }
        let since = store.position(date: Date().addingTimeInterval(-3600))
        let pred = NSPredicate(format: "subsystem == %@", "com.macloving.sonique")
        guard let entries = try? store.getEntries(at: since, matching: pred) else { return "(no entries)\n" }
        return entries.compactMap { $0 as? OSLogEntryLog }.suffix(2000).map { "\($0.date.formatted(.iso8601)) [\($0.category)] \($0.composedMessage)" }.joined(separator: "\n")
    }
}

extension DocumentModel {
    /// Tools ▸ Screenshot: renders our own window content to PNG (no Screen Recording permission).
    public func captureScreenshot() {
        guard let window = NSApp.keyWindow, let view = window.contentView else { return }
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        guard let rep else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(displayName) Screenshot.png"
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try png.write(to: url)
            toast("Screenshot saved.", style: .success)
        } catch { present(error) }
    }
}
