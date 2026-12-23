import Foundation

/// The main-actor side of a script run: every script API call that touches the project ends up
/// here, executed on the main actor while the script thread waits.
@MainActor final class HostBridge {
    let host: any ScriptHost
    private var commandsByID: [String: CommandInfo] = [:]

    init(host: any ScriptHost) {
        self.host = host
        refreshCommands()
    }

    private func refreshCommands() {
        commandsByID = Dictionary(host.commands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func commandsValue() -> CommandValue {
        refreshCommands()
        return .array(host.commands.map(\.commandValue))
    }

    func run(_ id: String, _ parameters: [String: CommandValue]) async throws -> CommandValue {
        if commandsByID[id] == nil { refreshCommands() }
        guard let info = commandsByID[id] else { throw ScriptHostError.unknownCommand(id) }
        return try await host.execute(id, ParameterResolver.resolve(parameters, for: info))
    }

    func project() -> CommandValue { host.projectInfo() }

    func read(track: String, channel: Int, start: Double, frames: Int) throws -> [Float] {
        let samples = try host.readSamples(track: track, channel: channel, start: start, frames: frames)
        guard samples.count == frames else {
            throw ScriptHostError.commandFailed(command: "samples.read", reason: "host returned \(samples.count) samples, expected \(frames)")
        }
        return samples
    }

    func write(track: String, channel: Int, start: Double, samples: [Float]) throws {
        try host.writeSamples(track: track, channel: channel, start: start, samples: samples)
    }

    func open(path: String) async throws {
        try await host.openFile(Self.fileURL(path))
    }

    func export(path: String, format: String?, options: [String: CommandValue]) async throws -> CommandValue {
        let url = Self.fileURL(path)
        let fmt = (format?.isEmpty == false ? format : nil) ?? url.pathExtension
        guard !fmt.isEmpty else {
            throw ScriptHostError.invalidParameter(command: "sonique.export", parameter: "format", reason: "give a format or a file extension")
        }
        let target = url.pathExtension.isEmpty ? url.appendingPathExtension(fmt.lowercased()) : url
        try await host.exportFile(target, format: fmt.lowercased(), options: options)
        return .string(target.path)
    }

    /// Absolute paths as-is; `~` expands to the home directory.
    static func fileURL(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }
}
