import AppKit
import SoniqueAudio
import SoniqueCore
import SoniqueDSP
import SoniqueIO
import SoniqueScripting
import UniformTypeIdentifiers

/// The app side of Sonique Script and macros: runs every core command against the current
/// document (or the one a script opened), plus all effects (`effect.<id>`) and macros.
@MainActor
public final class SoniqueScriptHost: ScriptHost {
    public static let shared = SoniqueScriptHost()
    /// Document scripts act on; defaults to the frontmost project.
    public weak var pinnedDocument: DocumentModel?
    public var logSink: ((String) -> Void)?
    /// Macro library (falls back to a temporary directory if Application Support is unavailable).
    public let macros: MacroLibrary? = (try? MacroLibrary()) ?? (try? MacroLibrary(directory: FileManager.default.temporaryDirectory.appending(path: "SoniqueMacros")))

    /// Canonical script effect names → registry IDs.
    static let effectAliases: [String: String] = [
        "highPass": "highPassFilter", "lowPass": "lowPassFilter", "notch": "notchFilter", "bassTreble": "bassAndTreble",
        "changeSpeed": "changeSpeedAndPitch", "dtmf": "dtmfTones", "repeatAudio": "repeat",
    ]

    static func descriptor(forCommand id: String) -> EffectDescriptor? {
        guard id.hasPrefix(CoreCommandID.effectPrefix) else { return nil }
        let name = String(id.dropFirst(CoreCommandID.effectPrefix.count))
        if let d = EffectRegistry.descriptor(id: name) { return d }
        return EffectRegistry.descriptor(id: "sonique." + (effectAliases[name] ?? name))
    }

    var document: DocumentModel? { pinnedDocument ?? AppController.shared.currentDocument }

    func requireDocument() throws -> DocumentModel {
        guard let d = document else { throw ScriptHostError.commandFailed(command: CoreCommandID.selectAll, reason: "No project is open.") }
        return d
    }

    public var commands: [CommandInfo] {
        var list = CoreCommandCatalog.commands + EffectCommands.commands()
        // Canonical aliases stay callable even though the registry IDs differ.
        list += macros?.commandInfos ?? []
        return list
    }

    public func log(_ message: String) { logSink?(message) }

    // MARK: Execute

    public func execute(_ commandID: String, _ p: [String: CommandValue]) async throws -> CommandValue {
        if commandID.hasPrefix(CoreCommandID.macroPrefix) {
            guard let macro = macros?.macro(commandID: commandID) else { throw ScriptHostError.unknownCommand(commandID) }
            let report = await MacroRunner(host: self).run(macro, options: MacroRunOptions())
            return .bool(report.succeeded)
        }
        if let d = SoniqueScriptHost.descriptor(forCommand: commandID) {
            return try await runEffect(d, p)
        }
        func time(_ key: String, _ fallback: Double) -> Double { p[key]?.doubleValue ?? fallback }
        switch commandID {
        case CoreCommandID.newProject:
            pinnedDocument = AppController.shared.host?.makeNewDocument()
            return .bool(pinnedDocument != nil)
        case CoreCommandID.openProject:
            guard let path = p["path"]?.stringValue else { throw ScriptHostError.missingParameter(command: commandID, parameter: "path") }
            try await openFile(URL(fileURLWithPath: path))
            return .bool(true)
        case CoreCommandID.chooseFolder, CoreCommandID.chooseFile:
            let panel = NSOpenPanel()
            panel.canChooseDirectories = commandID == CoreCommandID.chooseFolder
            panel.canChooseFiles = commandID == CoreCommandID.chooseFile
            panel.canCreateDirectories = true
            if let prompt = p["prompt"]?.stringValue { panel.message = prompt }
            if let types = p["types"]?.arrayValue?.compactMap(\.stringValue) { panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) } }
            guard panel.runModal() == .OK, let url = panel.url else { return .null }
            return .string(url.path)
        default:
            break
        }
        let d = try requireDocument()
        let sel = d.selection
        switch commandID {
        case CoreCommandID.selectAll: d.selectAll()
        case CoreCommandID.selectNone: d.selectNone()
        case CoreCommandID.selectRange:
            let origin: Double = switch p["relativeTo"]?.stringValue {
            case "projectEnd": d.project.duration
            case "selectionStart": sel.start
            case "selectionEnd": sel.end
            default: 0
            }
            let tracks = resolveTracks(p, d)
            d.select { _, s in
                s.setRange(origin + time("start", 0), origin + time("end", 0))
                if let tracks { s.trackIDs = tracks }
            }
        case CoreCommandID.selectTracks:
            let ids = resolveTracks(p, d) ?? []
            d.select { _, s in
                switch p["mode"]?.stringValue {
                case "add": s.trackIDs.formUnion(ids)
                case "remove": s.trackIDs.subtract(ids)
                default: s.trackIDs = ids
                }
            }
        case CoreCommandID.selectClip:
            guard let cid = p["clip"]?.stringValue.flatMap(UUID.init(uuidString:)), let (ti, ci) = d.project.locate(clip: cid) else { throw ScriptHostError.invalidParameter(command: commandID, parameter: "clip", reason: "no such clip") }
            let c = d.project.tracks[ti].clips[ci], tid = d.project.tracks[ti].id
            d.select { _, s in s.setRange(c.start, c.end); s.trackIDs = [tid]; s.clipIDs = [cid] }
        case CoreCommandID.setCursor: d.moveCursor(to: time("time", 0))
        case CoreCommandID.undo: d.store.undo()
        case CoreCommandID.redo: d.store.redo()
        case CoreCommandID.cut: d.cut()
        case CoreCommandID.copy: d.copy()
        case CoreCommandID.paste: d.paste()
        case CoreCommandID.delete: d.deleteSelection()
        case CoreCommandID.duplicate: d.duplicateSelection()
        case CoreCommandID.splitCut: d.splitCut()
        case CoreCommandID.splitDelete: d.splitDelete()
        case CoreCommandID.silenceAudio: d.silenceSelection()
        case CoreCommandID.trimAudio: d.trimToSelection()
        case CoreCommandID.split: d.split()
        case CoreCommandID.splitNew: d.splitNew()
        case CoreCommandID.join: d.join()
        case CoreCommandID.detachAtSilences: await d.splitAtSilences(thresholdDB: -40, minDuration: 0.5, detach: true).value
        case CoreCommandID.addLabel:
            let start = p["start"]?.doubleValue ?? sel.start
            let end = p["end"]?.doubleValue
            var id: LabelID?
            d.edit("Add Marker") { proj, s in
                if let tid = p["track"]?.stringValue.flatMap(UUID.init(uuidString:)) { s.trackIDs = [tid] }
                id = Edit.addLabel(&proj, &s, start: start, end: end, text: p["text"]?.stringValue ?? "")
            }
            return id.map { .string($0.uuidString) } ?? .null
        case CoreCommandID.removeLabel:
            guard let lid = p["label"]?.stringValue.flatMap(UUID.init(uuidString:)) else { throw ScriptHostError.missingParameter(command: commandID, parameter: "label") }
            d.edit("Delete Marker") { proj, _ in Edit.deleteLabels(&proj, ids: [lid]) }
        case CoreCommandID.editLabel:
            guard let lid = p["label"]?.stringValue.flatMap(UUID.init(uuidString:)) else { throw ScriptHostError.missingParameter(command: commandID, parameter: "label") }
            d.edit("Edit Marker") { proj, _ in
                Edit.updateLabel(&proj, id: lid) { l in
                    if let t = p["text"]?.stringValue { l.text = t }
                    if let s = p["start"]?.doubleValue { l.start = s }
                    if let e = p["end"]?.doubleValue { l.end = e }
                }
            }
        case CoreCommandID.addTrack:
            let kind: TrackKind = p["kind"]?.stringValue == "label" ? .label : .audio
            var id = UUID()
            d.edit("Add Track") { proj, s in
                id = Edit.addTrack(&proj, &s, kind: kind, channels: max(1, min(p["channels"]?.intValue ?? 1, 2)), name: p["name"]?.stringValue)
            }
            return .string(id.uuidString)
        case CoreCommandID.removeTrack:
            guard let t = try resolveTrack(p["track"], d) else { throw ScriptHostError.unknownTrack(p["track"]?.stringValue ?? "") }
            d.removeTrack(t.id)
        case CoreCommandID.setTrack:
            guard let t = try resolveTrack(p["track"], d) else { throw ScriptHostError.unknownTrack(p["track"]?.stringValue ?? "") }
            d.updateTrack(t.id, name: "Change Track") { tr in
                if let n = p["name"]?.stringValue { tr.name = n }
                if let g = p["gain"]?.doubleValue { tr.gainDB = g }
                if let pan = p["pan"]?.doubleValue { tr.pan = pan }
                if let m = p["mute"]?.boolValue { tr.isMuted = m }
                if let so = p["solo"]?.boolValue { tr.isSoloed = so }
            }
        case CoreCommandID.mixAndRender:
            if let ids = resolveTracks(p, d) { d.select { _, s in s.trackIDs = ids } }
            d.mixAndRender(toNewTrack: true)
        case CoreCommandID.stereoToMono:
            if let ids = resolveTracks(p, d) { d.select { _, s in s.trackIDs = ids } }
            d.mixStereoToMono()
        case CoreCommandID.setProjectRate: d.setProjectRate(p["rate"]?.doubleValue ?? d.project.sampleRate)
        case CoreCommandID.setTempo: d.edit("Change Tempo") { proj, _ in proj.tempo = p["bpm"]?.doubleValue ?? proj.tempo }
        case CoreCommandID.importAudio:
            guard let path = p["path"]?.stringValue else { throw ScriptHostError.missingParameter(command: commandID, parameter: "path") }
            await d.importFiles([URL(fileURLWithPath: path)], at: p["start"]?.doubleValue ?? 0, intoSelectedTrack: false)?.value
        case CoreCommandID.save:
            NSApp.sendAction(#selector(NSDocument.save(_:)), to: nil, from: nil)
        case CoreCommandID.exportAudio:
            let format = p["format"]?.stringValue ?? "wav"
            let url: URL
            if let path = p["path"]?.stringValue { url = URL(fileURLWithPath: path) } else {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "\(d.displayName).\(format)"
                guard panel.runModal() == .OK, let u = panel.url else { return .null }
                url = u
            }
            try await exportFile(url, format: format, options: p)
            return .string(url.path)
        case CoreCommandID.exportLabels:
            guard let path = p["path"]?.stringValue else { throw ScriptHostError.missingParameter(command: commandID, parameter: "path") }
            let labels = d.project.tracks.filter { $0.kind == .label }.flatMap(\.labels).sorted { $0.start < $1.start }
            try LabelFile.export(labels).write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
        case CoreCommandID.exportMultiple:
            d.sheet = .exportMultiple
        case CoreCommandID.play: d.play()
        case CoreCommandID.stop: d.stop()
        case CoreCommandID.seek: d.seek(to: time("time", 0))
        case CoreCommandID.measureLoudness:
            guard let samples = d.selectionSamples(range: d.selection.isCursor ? TimeRange(0, d.project.duration) : d.selection.range, maxSeconds: 7200) else { return .null }
            let m = LoudnessMeter.measure(samples, sampleRate: d.project.sampleRate)
            return .object(["integrated": .number(m.integrated.isFinite ? m.integrated : -70), "range": .number(m.range), "truePeak": .number(m.truePeak.isFinite ? m.truePeak : -144)])
        default:
            // Any registered menu command is callable too (e.g. "view.fitWidth").
            guard AppController.shared.run(CommandID(commandID), document: d, parameters: p.compactMapValues(Self.argument)) else {
                throw ScriptHostError.unknownCommand(commandID)
            }
        }
        return .null
    }

    static func argument(_ v: CommandValue) -> CommandArgument? {
        switch v {
        case let .number(n): .number(n)
        case let .string(s): .string(s)
        case let .bool(b): .bool(b)
        default: nil
        }
    }

    private func runEffect(_ d: EffectDescriptor, _ values: [String: CommandValue]) async throws -> CommandValue {
        let doc = try requireDocument()
        let params = try EffectCommands.effectParameters(values, for: d)
        let before = doc.store.history.entries.count
        let reportsBefore = Set(doc.analysisRuns.keys)
        await doc.applyDescriptorDirectly(d, parameters: params)?.value
        if d.kind == .analyzer, let id = Set(doc.analysisRuns.keys).subtracting(reportsBefore).first, let run = doc.analysisRuns[id] {
            if doc.sheet == .analysisReport(id: id) { doc.sheet = nil }
            return .array(run.reports.map { r in
                .object(["track": .string(r.track), "lines": .object(Dictionary(r.report.lines.map { ($0.label, CommandValue.string($0.value)) }, uniquingKeysWith: { a, _ in a }))])
            })
        }
        return .bool(doc.store.history.entries.count > before || d.kind == .analyzer)
    }

    // MARK: Project info and samples

    public func projectInfo() -> CommandValue {
        guard let d = document else { return .null }
        let p = d.project
        let s = d.selection
        return .object([
            "name": .string(d.displayName),
            "sampleRate": .number(p.sampleRate),
            "tempo": .number(p.tempo),
            "duration": .number(p.duration),
            "selection": .object(["start": .number(s.start), "end": .number(s.end), "tracks": .array(s.trackIDs.map { .string($0.uuidString) })]),
            "tracks": .array(p.tracks.map { t in
                .object([
                    "id": .string(t.id.uuidString), "name": .string(t.name), "kind": .string(t.kind.rawValue),
                    "channels": .number(Double(t.channelCount)), "gain": .number(t.gainDB), "pan": .number(t.pan),
                    "mute": .bool(t.isMuted), "solo": .bool(t.isSoloed),
                    "clips": .array(t.clips.map { .object(["id": .string($0.id.uuidString), "name": .string($0.name), "start": .number($0.start), "end": .number($0.end)]) }),
                    "labels": .array(t.labels.map { .object(["id": .string($0.id.uuidString), "start": .number($0.start), "end": .number($0.end), "text": .string($0.text)]) }),
                ])
            }),
        ])
    }

    func resolveTrack(_ v: CommandValue?, _ d: DocumentModel) throws -> Track? {
        guard let v else { return nil }
        if let s = v.stringValue {
            if let id = UUID(uuidString: s) { return d.project.track(id: id) }
            return d.project.tracks.first { $0.name == s }
        }
        if let i = v.intValue, d.project.tracks.indices.contains(i) { return d.project.tracks[i] }
        return nil
    }

    func resolveTracks(_ p: [String: CommandValue], _ d: DocumentModel) -> Set<TrackID>? {
        if let arr = p["tracks"]?.arrayValue {
            return Set(arr.compactMap { try? resolveTrack($0, d) }.map(\.id))
        }
        if let i = p["trackIndex"]?.intValue {
            let n = p["trackCount"]?.intValue ?? 1
            return Set(d.project.tracks.enumerated().filter { $0.offset >= i && $0.offset < i + n }.map(\.element.id))
        }
        return nil
    }

    public func readSamples(track: String, channel: Int, start: Double, frames: Int) throws -> [Float] {
        let d = try requireDocument()
        guard let t = try resolveTrack(.string(track), d), t.kind == .audio else { throw ScriptHostError.unknownTrack(track) }
        let rate = d.project.sampleRate
        let clips = try t.clips.map { try $0.flattened(projectRate: rate) }
        let reader = TrackTimelineReader(clips: clips, store: d.store.blocks, sampleRate: rate, channelCount: t.channelCount)
        var out = [Float](repeating: 0, count: max(frames, 0))
        try out.withMutableBase { try reader.read(channel: min(max(channel, 0), t.channelCount - 1), frame: Int64((start * rate).rounded()), count: frames, into: $0) }
        return out
    }

    public func writeSamples(track: String, channel: Int, start: Double, samples: [Float]) throws {
        let d = try requireDocument()
        guard let t = try resolveTrack(.string(track), d), t.kind == .audio else { throw ScriptHostError.unknownTrack(track) }
        let rate = d.project.sampleRate
        let startFrame = Int64((start * rate).rounded())
        let end = start + Double(samples.count) / rate
        let ch = min(max(channel, 0), t.channelCount - 1)
        let store = d.store.blocks
        let tid = t.id
        try d.store.perform("Script: Write Samples") { p, _ in
            guard let ti = p.trackIndex(id: tid) else { return }
            var covered = false
            for ci in p.tracks[ti].clips.indices {
                var c = try p.tracks[ti].clips[ci].flattened(projectRate: rate)
                let c0 = Int64((c.start * rate).rounded()), c1 = c0 + c.visibleSourceLength
                let a = max(startFrame, c0), b = min(startFrame + Int64(samples.count), c1)
                guard b > a else { continue }
                covered = true
                let slice = Array(samples[Int(a - startFrame)..<Int(b - startFrame)])
                let seq = try store.writeSequence(slice)
                c.channels[ch] = c.channels[ch].replacing(from: c.trimStart + (a - c0), count: b - a, with: seq)
                c.renderCache = nil
                p.tracks[ti].clips[ci] = c
            }
            if !covered {
                let seq = try store.writeSequence(samples)
                var channels = Array(repeating: SampleSequence.silence(length: Int64(samples.count)), count: p.tracks[ti].channelCount)
                channels[ch] = seq
                p.tracks[ti].clips.append(Clip(name: "Script", start: start, sampleRate: rate, channels: channels))
            }
            _ = end
        }
    }

    // MARK: Files

    public func openFile(_ url: URL) async throws {
        guard let host = AppController.shared.host else { throw ScriptHostError.commandFailed(command: CoreCommandID.openProject, reason: "No app host") }
        pinnedDocument = try await host.openDocument(url)
    }

    public func exportFile(_ url: URL, format: String, options: [String: CommandValue]) async throws {
        let d = try requireDocument()
        let fmt = ExportFormat.allCases.first { $0.rawValue == format.lowercased() || $0.fileExtension == format.lowercased() } ?? .wav
        var s = ExportSettings.defaults(for: fmt)
        s.sampleRate = options[ExportOptionKey.sampleRate]?.doubleValue ?? (fmt.supportedSampleRates.isEmpty || fmt.supportedSampleRates.contains(d.project.sampleRate) ? d.project.sampleRate : 48_000)
        s.channelCount = options[ExportOptionKey.channels]?.intValue ?? min(d.project.audioTracks.map(\.channelCount).max() ?? 2, 2)
        if let br = options[ExportOptionKey.bitRate]?.intValue { s.mp3Bitrate = br; s.aacBitrate = br; s.opusBitrate = br }
        if let bd = options[ExportOptionKey.bitDepth]?.intValue {
            s.pcmFormat = bd >= 32 ? .float32 : (bd >= 24 ? .int24 : .int16)
            s.flacBitDepth = bd >= 24 ? 24 : 16
        }
        if let q = options[ExportOptionKey.quality]?.doubleValue { s.vorbisQuality = q; s.mp3VBRQuality = Int(q) }
        let range: TimeRange? = options[ExportOptionKey.range]?.stringValue == "selection" && !d.selection.isCursor ? d.selection.range : nil
        let job = ExportJob(project: d.project, store: d.store.blocks, range: range, trackIDs: nil, settings: s,
                            includeMasterEffects: options[ExportOptionKey.includeMasterEffects]?.boolValue ?? true,
                            normalize: options[ExportOptionKey.normalize]?.boolValue ?? false, trimSilence: false,
                            metadata: d.project.metadata, chapters: d.chapters(in: range), url: url)
        guard await d.performExport(job, revealAfter: false) != nil else {
            throw ScriptHostError.commandFailed(command: CoreCommandID.exportAudio, reason: "Export failed.")
        }
    }
}
