import Foundation
import os
import SoniqueCore
import Synchronization

/// Keeps the pages of mmapped sample blocks the playhead is about to reach resident, so the
/// render callback only touches RAM. This replaces per-clip ring buffers: blocks are
/// immutable and memory-mapped, so a `madvise(MADV_WILLNEED)` hint `horizon` seconds ahead
/// makes the kernel read them in asynchronously, with no copying and no buffer management.
///
/// Runs a thread only while playing (every 250 ms). The horizon adapts to a memory budget
/// (256 MB, or 128 MB on machines with ≤ 8 GB) and shrinks under memory pressure, which also
/// trims block-mapping caches.
final class Prefetcher: @unchecked Sendable {
    private let snapshots: @Sendable () -> RenderSnapshot?
    private let playhead: @Sendable () -> Double
    private let running = AtomicFlag()
    private let budget: AtomicDouble
    private let defaultBudget: Double
    private var pressureSource: (any DispatchSourceMemoryPressure)?
    private let onPressure: @Sendable (_ critical: Bool) -> Void
    private static let log = Logger(subsystem: "com.macloving.sonique", category: "Prefetch")
    static let minimumHorizon = 2.0
    static let maximumHorizon = 10.0

    init(snapshots: @escaping @Sendable () -> RenderSnapshot?, playhead: @escaping @Sendable () -> Double, onPressure: @escaping @Sendable (Bool) -> Void) {
        self.snapshots = snapshots
        self.playhead = playhead
        self.onPressure = onPressure
        defaultBudget = ProcessInfo.processInfo.physicalMemory <= 8 << 30 ? 128 * 1_048_576 : 256 * 1_048_576
        budget = AtomicDouble(defaultBudget)
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let event = source.data
            if event.contains(.critical) {
                budget.store(defaultBudget / 8)
                onPressure(true)
                Prefetcher.log.notice("Memory pressure critical: prefetch budget reduced")
            } else if event.contains(.warning) {
                budget.store(defaultBudget / 4)
                onPressure(false)
            } else {
                budget.store(defaultBudget)
            }
        }
        source.resume()
        pressureSource = source
    }

    deinit { pressureSource?.cancel() }

    /// Seconds ahead to keep resident for a snapshot (≥ 2 s).
    func horizon(for snapshot: RenderSnapshot) -> Double {
        let rt = snapshot.rt.pointee
        var channels = 0
        for i in 0..<rt.trackCount { channels += rt.tracks[i].channelCount }
        let bytesPerSecond = Double(max(channels, 1)) * snapshot.sampleRate * 4
        return min(max(budget.load() / bytesPerSecond, Prefetcher.minimumHorizon), Prefetcher.maximumHorizon)
    }

    func start() {
        guard !running.load() else { return }
        running.store(true)
        let thread = Thread { [self] in
            while running.load() {
                if let snap = snapshots() { prefetch(snap, from: playhead(), seconds: horizon(for: snap)) }
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        thread.name = "Sonique Prefetch"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func stop() { running.store(false) }

    /// Hints the kernel to page in every block span audible in `[time, time + seconds)`.
    func prefetch(_ snapshot: RenderSnapshot, from time: Double, seconds: Double) {
        let rt = snapshot.rt.pointee
        let a = Int64(max(time, 0) * snapshot.sampleRate)
        let b = a + Int64(seconds * snapshot.sampleRate)
        for ti in 0..<rt.trackCount {
            let t = rt.tracks[ti]
            for ri in 0..<t.regionCount {
                let r = t.regions[ri]
                guard r.end > a, r.start < b else { continue }
                let clip = t.clips[r.clip]
                let from = max(r.start, a), to = min(r.end, b)
                for c in 0..<clip.channelCount {
                    touch(clip.channels[c], from: from - clip.timelineStart + clip.sourceOffset, to: to - clip.timelineStart + clip.sourceOffset, blocks: snapshot.blocks)
                }
            }
        }
    }

    private func touch(_ list: SpanList, from s0: Int64, to s1: Int64, blocks: [SampleBlock]) {
        guard list.count > 0 else { return }
        var s = max(s0, 0)
        let end = min(s1, list.length)
        while s < end {
            let si = list.span(containing: s)
            let spanEnd = list.starts[si + 1]
            let idx = Int(list.blockIndex[si])
            if idx >= 0, idx < blocks.count {
                let within = Int(s - list.starts[si])
                let count = Int(min(spanEnd, end) - s)
                blocks[idx].willNeed(offset: Int(list.blockOffset[si]) + within, count: count)
            }
            s = spanEnd
        }
    }
}
