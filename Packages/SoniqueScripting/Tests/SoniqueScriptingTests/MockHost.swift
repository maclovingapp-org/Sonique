import Foundation
@testable import SoniqueScripting

/// An in-memory project that implements the host contract closely enough to run real scripts.
@MainActor final class MockHost: ScriptHost {
    struct Clip { var id: String; var name: String; var start: Double; var end: Double }
    struct Label { var id: String; var start: Double; var end: Double; var text: String }
    struct Track {
        var id: String
        var name: String
        var kind: String
        var channels: [[Float]]
        var clips: [Clip] = []
        var labels: [Label] = []
    }

    var rate = 48_000.0
    var tempo = 120.0
    var tracks: [Track] = []
    var selection: (start: Double, end: Double, tracks: [String]) = (0, 0, [])
    var executed: [(id: String, params: [String: CommandValue])] = []
    var logs: [String] = []
    var opened: [URL] = []
    var exported: [(url: URL, format: String, options: [String: CommandValue])] = []
    /// Commands that throw `commandFailed` when executed.
    var failing: Set<String> = []
    /// Artificial latency of `execute` (for cancellation tests).
    var executeDelay: Duration?
    var chooseFolderResult: String?
    var extraCommands: [CommandInfo] = []
    private var nextID = 1

    var commands: [CommandInfo] { CoreCommandCatalog.commands + CoreCommandCatalog.canonicalEffects + extraCommands }

    var executedIDs: [String] { executed.map(\.id) }

    var duration: Double {
        tracks.map { t in max(Double(t.channels.first?.count ?? 0) / rate, t.clips.map(\.end).max() ?? 0) }.max() ?? 0
    }

    @discardableResult func addAudioTrack(name: String, channels: [[Float]]) -> String {
        let id = makeID("t")
        let end = Double(channels.first?.count ?? 0) / rate
        tracks.append(Track(id: id, name: name, kind: "audio", channels: channels, clips: [Clip(id: makeID("c"), name: name, start: 0, end: end)]))
        return id
    }

    func makeID(_ prefix: String) -> String {
        defer { nextID += 1 }
        return "\(prefix)\(nextID)"
    }

    func execute(_ commandID: String, _ parameters: [String: CommandValue]) async throws -> CommandValue {
        executed.append((commandID, parameters))
        if let executeDelay { try await Task.sleep(for: executeDelay) }
        if failing.contains(commandID) { throw ScriptHostError.commandFailed(command: commandID, reason: "mock failure") }
        switch commandID {
        case CoreCommandID.selectAll:
            selection = (0, duration, tracks.map(\.id))
        case CoreCommandID.selectRange:
            let base: Double = parameters["relativeTo"]?.stringValue == "projectEnd" ? duration : 0
            let ids = parameters["tracks"]?.arrayValue?.compactMap(\.stringValue) ?? tracks.map(\.id)
            selection = (base + (parameters["start"]?.doubleValue ?? 0), base + (parameters["end"]?.doubleValue ?? 0), ids)
        case CoreCommandID.addTrack:
            let id = makeID("t")
            let kind = parameters["kind"]?.stringValue ?? "audio"
            let channels = kind == "audio" ? [[Float]](repeating: [], count: parameters["channels"]?.intValue ?? 1) : []
            tracks.append(Track(id: id, name: parameters["name"]?.stringValue ?? "Track", kind: kind, channels: channels))
            return .string(id)
        case CoreCommandID.addLabel:
            let start = parameters["start"]?.doubleValue ?? selection.start
            let label = Label(id: makeID("l"), start: start, end: parameters["end"]?.doubleValue ?? start, text: parameters["text"]?.stringValue ?? "")
            if let i = tracks.firstIndex(where: { $0.kind == "label" }) {
                tracks[i].labels.append(label)
            } else {
                tracks.append(Track(id: makeID("t"), name: "Labels", kind: "label", channels: [], labels: [label]))
            }
            return .string(label.id)
        case CoreCommandID.chooseFolder:
            return chooseFolderResult.map(CommandValue.string) ?? .null
        case CoreCommandID.measureLoudness:
            return ["integrated": -18.5, "momentaryMax": -12, "shortTermMax": -14, "range": 6.5, "truePeak": -1.2, "peak": -1.3, "rms": -20]
        default:
            break
        }
        return .null
    }

    func projectInfo() -> CommandValue {
        .object([
            "name": "Mock", "rate": .number(rate), "tempo": .number(tempo), "duration": .number(duration),
            "selection": ["start": .number(selection.start), "end": .number(selection.end), "tracks": .array(selection.tracks.map(CommandValue.string))],
            "tracks": .array(tracks.map { t in
                .object([
                    "id": .string(t.id), "name": .string(t.name), "kind": .string(t.kind), "channels": .number(Double(t.channels.count)),
                    "gain": 0, "pan": 0, "mute": false, "solo": false,
                    "clips": .array(t.clips.map { ["id": .string($0.id), "name": .string($0.name), "start": .number($0.start), "end": .number($0.end)] }),
                    "labels": .array(t.labels.map { ["id": .string($0.id), "start": .number($0.start), "end": .number($0.end), "text": .string($0.text)] }),
                ])
            }),
        ])
    }

    func readSamples(track: String, channel: Int, start: Double, frames: Int) throws -> [Float] {
        guard let t = tracks.first(where: { $0.id == track }) else { throw ScriptHostError.unknownTrack(track) }
        guard t.channels.indices.contains(channel) else { throw ScriptHostError.invalidRange("channel \(channel)") }
        let data = t.channels[channel]
        let first = Int((start * rate).rounded())
        var out = [Float](repeating: 0, count: frames)
        let lo = max(first, 0), hi = min(first + frames, data.count)
        if lo < hi { for i in lo..<hi { out[i - first] = data[i] } }
        return out
    }

    func writeSamples(track: String, channel: Int, start: Double, samples: [Float]) throws {
        guard let ti = tracks.firstIndex(where: { $0.id == track }) else { throw ScriptHostError.unknownTrack(track) }
        guard tracks[ti].channels.indices.contains(channel) else { throw ScriptHostError.invalidRange("channel \(channel)") }
        let first = Int((start * rate).rounded())
        guard first >= 0 else { throw ScriptHostError.invalidRange("start") }
        var data = tracks[ti].channels[channel]
        if data.count < first + samples.count { data.append(contentsOf: [Float](repeating: 0, count: first + samples.count - data.count)) }
        data.replaceSubrange(first..<(first + samples.count), with: samples)
        tracks[ti].channels[channel] = data
    }

    func openFile(_ url: URL) async throws {
        if url.lastPathComponent.contains("broken") { throw ScriptHostError.commandFailed(command: "open", reason: "unreadable") }
        opened.append(url)
    }

    func exportFile(_ url: URL, format: String, options: [String: CommandValue]) async throws {
        exported.append((url, format, options))
    }

    func log(_ message: String) { logs.append(message) }
}
