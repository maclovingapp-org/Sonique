import Foundation
import SoniqueDSP
@testable import SoniquePlugins

/// Body of the crash exit test (runs in a child process). Exit code 0 = pass; other codes pinpoint the failing step.
enum CrashProbe {
    static func run() async {
        let before = hostingServicePIDs()
        guard let host = try? await AudioUnitHost.load(Fixtures.lowpass), host.isOutOfProcess else {
            report("SKIPPED: cannot host out of process")
            return
        }
        let processor = AudioUnitProcessor(host: host)
        processor.prepare(sampleRate: 48_000, maximumFrames: 512, channelCount: 1)
        processor.setParameters(EffectParameters([String(Fixtures.lowpassCutoff): .number(300)]))
        let x = Signal.sine(9_000, count: 4_096)
        let wet = Signal.runRealtime(processor, [x], block: 512)[0]
        guard Signal.rms(wet[2_048...]) < Signal.rms(x[2_048...]) * 0.1 else { exit(20) }

        let spawned = hostingServicePIDs().subtracting(before)
        // Only kill a service we can attribute to this process unambiguously.
        guard spawned.count == 1, let pid = spawned.first else {
            report("SKIPPED: hosting service not attributable (\(spawned.count) new)")
            return
        }
        let notified = Counter()
        host.addInvalidationHandler { _ in notified.increment() }
        guard kill(pid, SIGKILL) == 0 else { exit(21) }

        // Keep rendering like the engine would; the render path detects the dead service.
        var detected = false
        for _ in 0..<500 {
            _ = Signal.runRealtime(processor, [x], block: 512)
            if processor.isInvalidated {
                detected = true
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard detected else { exit(22) }
        // The watcher thread reports it off the audio thread.
        for _ in 0..<200 where !(host.isInvalidated && notified.value == 1) { try? await Task.sleep(for: .milliseconds(10)) }
        guard host.isInvalidated, notified.value == 1 else { exit(23) }
        // Audio keeps flowing (dry, latency-matched) and nothing crashed.
        guard Signal.runRealtime(processor, [x], block: 512)[0] == x else { exit(24) }
        // A fresh instance loads again (the system respawns the hosting service).
        guard let fresh = try? await AudioUnitHost.load(Fixtures.lowpass), !fresh.isInvalidated else { exit(25) }
        report(verifiedMarker)
    }

    static let verifiedMarker = "CRASH-DETECTED-AND-SURVIVED"

    private static func report(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    /// PIDs of Audio Unit hosting service processes (the out-of-process AU hosts).
    static func hostingServicePIDs() -> Set<Int32> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-x", "AUHostingServiceXPC_arrow|AUHostingServiceXPC|AUHostingService"]
        let pipe = Pipe()
        process.standardOutput = pipe
        do { try process.run() } catch { return [] }
        process.waitUntilExit()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return Set(text.split(separator: "\n").compactMap { Int32($0) })
    }
}
