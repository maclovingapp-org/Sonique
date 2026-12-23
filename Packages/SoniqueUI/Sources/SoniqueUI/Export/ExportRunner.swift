import Foundation
import os
import SoniqueAudio
import SoniqueCore
import SoniqueDSP
import SoniqueIO

/// Everything an export needs, captured on the main actor.
public struct ExportJob: Sendable {
    public var project: Project
    public var store: BlockStore
    public var range: TimeRange?
    public var trackIDs: Set<TrackID>?
    public var settings: ExportSettings
    public var includeMasterEffects: Bool
    public var normalize: Bool
    public var trimSilence: Bool
    public var metadata: ProjectMetadata
    public var chapters: [ChapterMark]
    public var url: URL
    /// Leave muted tracks out (and play only soloed ones). Off when each track is exported on its own.
    public var respectMuteSolo: Bool = true
    /// nil follows the range: whole-project jobs keep tails, explicit intervals stay exact.
    public var includeEffectTails: Bool? = nil
}

/// Renders the mix and streams it into the encoder (runs off the main actor).
public enum ExportRunner {
    static let signposter = OSSignposter(subsystem: "com.macloving.sonique", category: "Export")
    static let silenceThreshold: Float = 0.001  // −60 dBFS

    public static func run(_ job: ExportJob, progress: @Sendable (Double) -> Void) throws {
        let state = signposter.beginInterval("Export")
        defer { signposter.endInterval("Export", state) }
        let channels = max(1, min(job.settings.channelCount, 2))
        var options = MixdownOptions(range: job.range, trackIDs: job.trackIDs, includeMasterEffects: job.includeMasterEffects, channelCount: channels)
        options.respectMuteSolo = job.respectMuteSolo
        options.includeEffectTails = job.includeEffectTails ?? (job.range == nil)
        let rate = job.project.sampleRate
        func renderer() throws -> (MixdownRenderer, OfflineRenderEffects) {
            let effects = try OfflineRenderEffects(project: job.project, options: options)
            return (MixdownRenderer(project: job.project, store: job.store, options: options, effectFactory: effects.factory), effects)
        }

        // Optional analysis pass: peak and non-silent extent.
        var gain: Float = 1
        var firstFrame: Int64 = 0
        var lastFrame = Int64.max
        let passes = (job.normalize || job.trimSilence) ? 2.0 : 1.0
        if passes == 2 {
            let (r, effects) = try renderer()
            let total = Double(max(r.outputFrameCount, 1))
            var pos: Int64 = 0, peak: Float = 0
            var first: Int64?, last: Int64 = 0
            try r.render { chunk in
                try Task.checkCancellation()
                let n = chunk.first?.count ?? 0
                for ch in chunk {
                    peak = max(peak, ch.withUnsafeBufferPointer { VectorOps.peak($0.base, n) })
                    if let i = ch.firstIndex(where: { abs($0) > silenceThreshold }) { first = min(first ?? .max, pos + Int64(i)) }
                    if let i = ch.lastIndex(where: { abs($0) > silenceThreshold }) { last = max(last, pos + Int64(i) + 1) }
                }
                pos += Int64(n)
                progress(Double(pos) / total / passes)
            }
            try effects.validate()
            if job.normalize && peak > 0 { gain = Float(pow(10, -1.0 / 20)) / peak }  // −1 dBFS
            if job.trimSilence, let f = first { firstFrame = f; lastFrame = last }
        }

        // Chapters shift with a trimmed start.
        let offset = Double(firstFrame) / rate
        let chapters = job.chapters.compactMap { c -> ChapterMark? in
            let s = c.start - offset, e = c.end - offset
            return e > 0 ? ChapterMark(start: max(0, s), end: e, title: c.title) : nil
        }
        let writer = try AudioFileWriter(url: job.url, settings: job.settings, inputSampleRate: rate, inputChannelCount: channels, metadata: job.metadata, chapters: chapters)
        let (r, effects) = try renderer()
        let total = Double(max(r.outputFrameCount, 1))
        var pos: Int64 = 0
        do {
            try r.render { chunk in
                try Task.checkCancellation()
                let n = chunk.first?.count ?? 0
                let a = max(firstFrame - pos, 0), b = min(lastFrame - pos, Int64(n))
                if b > a {
                    var data = chunk.map { Array($0[Int(a)..<Int(b)]) }
                    if gain != 1 { for i in data.indices { let n = data[i].count; data[i].withMutableBase { VectorOps.scale($0, n, by: gain) } } }
                    try withExtendedLifetime(data) {
                        let ptrs = data.map { d in d.withUnsafeBufferPointer { $0 } }
                        try writer.write(ptrs, frameCount: Int(b - a))
                    }
                }
                pos += Int64(n)
                progress(((passes - 1) + Double(pos) / total) / passes)
            }
            try effects.validate()
            try writer.finish()
        } catch {
            writer.cancel()
            throw error
        }
    }
}

extension DocumentModel {
    /// Chapters from label tracks within `range` (relative to its start).
    func chapters(in range: TimeRange?) -> [ChapterMark] {
        let labels = project.tracks.filter { $0.kind == .label }.flatMap(\.labels)
        let r = range ?? TimeRange(0, project.duration)
        let inRange = labels.filter { $0.start >= r.start && $0.start < r.end }.map { l -> MarkerLabel in
            var x = l
            x.start -= r.start
            x.end = max(x.start, min(l.end, r.end) - r.start)
            return x
        }
        return ChapterMark.fromLabels(inRange.sorted { $0.start < $1.start }, duration: r.duration)
    }

    /// Runs an export with a HUD; returns the URL on success. With `announce`, a result banner says where the
    /// file went, with Show in Finder (S-02, S-17).
    @discardableResult
    func performExport(_ job: ExportJob, revealAfter: Bool, announce: Bool = true, title: String? = nil) async -> URL? {
        let started = Date()
        do {
            try await runWithProgress(title ?? "Exporting \(job.url.lastPathComponent)") { progress in
                try ExportRunner.run(job, progress: progress)
            }
            if revealAfter { NSWorkspace.shared.activateFileViewerSelecting([job.url]) }
            let elapsed = Date().timeIntervalSince(started)
            if settings.prefs.importExport.notifyOnLongExports && elapsed > 20 {
                ExportNotifications.post(title: "Export finished", body: job.url.lastPathComponent)
            }
            if announce {
                let url = job.url
                banner(Banner("Exported “\(url.lastPathComponent)”.", style: .result, actionTitle: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                })
            }
            return job.url
        } catch is CancellationError {
            hints.show("Export canceled.")
        } catch {
            present(error)
        }
        return nil
    }
}

import AppKit
import UserNotifications

/// Optional "long export finished" notifications (only after the user opts in).
enum ExportNotifications {
    static func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
