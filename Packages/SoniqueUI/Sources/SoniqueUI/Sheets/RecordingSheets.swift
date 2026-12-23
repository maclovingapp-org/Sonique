import AppKit
import SoniqueAudio
import SoniqueCore
import SwiftUI

/// What Timer Record does when the recording ends.
public enum TimerRecordAfter: String, CaseIterable, Sendable {
    case nothing = "Do nothing", save = "Save the project", export = "Export to a folder"
}

extension DocumentModel {
    /// Timer Record (S-07): waits on the document, shows "TIMER · STARTS 14:30" in the LCD, and Stop cancels
    /// it. Recording goes through the recorder like the Record key, to the record target. Stopping early
    /// cancels the planned stop, so a later take is never cut short.
    public func startTimerRecording(at start: Date, duration: Double, after: TimerRecordAfter, exportFolder: URL? = nil) {
        cancelTimerRecording(silently: true)
        timerRecordStart = start
        timerRecordTask = Task { @MainActor [weak self] in
            let wait = start.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard let self, !Task.isCancelled else { return }
            self.timerRecordStart = nil
            self.record(newTrack: self.recordTargets.isEmpty)
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, self.recorder.isRecording else { return }
            self.timerRecordTask = nil
            self.stop()
            await self.finishTimerRecording(after, exportFolder: exportFolder)
        }
        hints.show("Timer set: recording starts at \(start.formatted(date: .omitted, time: .shortened))")
    }

    /// Stop while the timer waits, or Stop during a timed recording (the planned stop is cancelled).
    public func cancelTimerRecording(silently: Bool = false) {
        guard let t = timerRecordTask else { return }
        t.cancel()
        let wasWaiting = timerRecordStart != nil
        timerRecordTask = nil
        timerRecordStart = nil
        if wasWaiting && !silently { hints.show("Timer canceled") }
    }

    /// "TIMER · STARTS 14:30" while a timer waits.
    public var timerStateWord: String? {
        timerRecordStart.map { "TIMER · STARTS \($0.formatted(date: .omitted, time: .shortened))" }
    }

    private func finishTimerRecording(_ after: TimerRecordAfter, exportFolder: URL?) async {
        switch after {
        case .nothing: break
        case .save:
            // This document, not whichever window is in front; an unsaved project can't be saved unattended.
            if fileURL != nil {
                AppController.shared.run("file.save", document: self)
            } else {
                banner(Banner("The timed recording finished. Save the project to keep it.", style: .result, actionTitle: "Save…") { [weak self] in
                    if let self { AppController.shared.run("file.save", document: self) }
                })
            }
        case .export:
            guard let folder = exportFolder else { return }
            let s = lastExportSettings
            let url = folder.appending(path: "\(displayName) \(Date().formatted(.iso8601.year().month().day())).\(s.format.fileExtension)")
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() } }
            await performExport(ExportJob(project: project, store: store.blocks, range: nil, trackIDs: nil, settings: s,
                                          includeMasterEffects: true, normalize: false, trimSilence: false, metadata: project.metadata,
                                          chapters: chapters(in: nil), url: url), revealAfter: false)
        }
    }
}

/// Transport ▸ Timer Record…
struct TimerRecordSheet: View {
    @Bindable var model: DocumentModel
    enum StartMode: String, CaseIterable { case now = "Now", at = "At a Time", after = "After a Delay" }
    @State private var mode = StartMode.at
    @State private var time = Date().addingTimeInterval(120)
    @State private var delayMinutes = 1.0
    @State private var durationMinutes = 30.0
    @State private var after = TimerRecordAfter.save
    @State private var exportFolder: URL?
    @Environment(\.dismiss) private var dismiss

    /// The next time the clock reads the chosen hour and minute (today, or tomorrow if that has passed).
    var startDate: Date {
        switch mode {
        case .now: return Date()
        case .after: return Date().addingTimeInterval(delayMinutes * 60)
        case .at:
            let cal = Calendar.current
            let c = cal.dateComponents([.hour, .minute], from: time)
            let today = cal.date(bySettingHour: c.hour ?? 0, minute: c.minute ?? 0, second: 0, of: Date()) ?? Date()
            return today > Date() ? today : (cal.date(byAdding: .day, value: 1, to: today) ?? today)
        }
    }

    private var disabledReason: String? {
        if let r = model.recordDisabledReason { return r }
        if after == .export && exportFolder == nil { return "Choose a folder for the export." }
        return nil
    }

    var body: some View {
        NoirSheet("Timer Record", systemImage: "timer", width: .medium, primaryTitle: "Start Timer", primaryDisabledReason: disabledReason, primary: {
            model.startTimerRecording(at: startDate, duration: durationMinutes * 60, after: after, exportFolder: exportFolder)
            dismiss()
        }) {
            NoirSection("When to start") {
                NoirSegmented("When to start", selection: $mode) { ForEach(StartMode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                if mode == .at {
                    NoirRow("Start", detailText: startDate.formatted(date: .abbreviated, time: .shortened)) {
                        DatePicker("Start", selection: $time, displayedComponents: .hourAndMinute).datePickerStyle(.field).labelsHidden().fixedSize()
                    }
                }
                if mode == .after {
                    NoirRow("Delay") { NoirNumberField("Delay", value: $delayMinutes, in: 1...1440, unit: "min", fieldWidth: 56) }
                }
            }
            NoirSection("Recording", footer: "Keep Sonique open and your Mac awake. The LCD shows the timer, and Stop cancels it.") {
                NoirRow("Records to") { Text(model.recordTargetName ?? "A new track").foregroundStyle(Noir.ink2) }
                NoirRow("Length") { NoirNumberField("Length", value: $durationMinutes, in: 1...1440, unit: "min", fieldWidth: 56) }
                NoirPicker("When finished", selection: $after) { ForEach(TimerRecordAfter.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                if after == .export {
                    NoirRow("Folder", detailText: exportFolder?.lastPathComponent ?? "Not chosen") {
                        Button("Choose Folder…") { chooseFolder() }.buttonStyle(.noirCompact)
                    }
                }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Choose")
        if panel.runModal() == .OK { exportFolder = panel.url }
    }
}

/// Transport ▸ Measure Latency… (S-29): says that test sounds will play, one status while measuring, and
/// Cancel stops the measurement.
struct LatencySheet: View {
    @Bindable var model: DocumentModel
    @State private var task: Task<Void, Never>?
    @State private var result: Double?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NoirSheet("Measure Recording Latency", systemImage: "stopwatch", width: .medium, primaryTitle: "Measure",
                  primaryDisabledReason: task != nil ? "Measuring now. Keep quiet for a moment." : nil,
                  cancel: { task?.cancel(); model.engine.stopPreview(); dismiss() }, primary: { measure() }) {
            NoirNote("Sonique plays a few short test sounds and records them, to measure how late recorded audio arrives, so overdubs line up. Connect the interface's output to its input with a cable, or turn the speakers up so the microphone hears them.")
            if task != nil {
                HStack(spacing: 8) { NoirProgressRing(fraction: nil); Text("Measuring").font(.body) }
            }
            if let r = result {
                Label(String(format: "Round trip: %.1f ms, saved for this pair of devices.", r * 1000), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Noir.ok).font(.body)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Noir.warn).font(.body)
            }
        }
        .onDisappear { task?.cancel() }
    }

    private func measure() {
        error = nil
        task = Task { @MainActor in
            defer { task = nil }
            if !model.engine.microphoneAccess.isGranted {
                guard await model.engine.requestMicrophoneAccess() else { model.showMicrophoneDenied(); return }
            }
            do {
                let r = try await model.engine.measureLatency()
                if !Task.isCancelled { result = r }
            } catch let e { if !Task.isCancelled { error = e.localizedDescription } }
        }
    }
}
