import Dispatch
import Foundation
import Synchronization

/// Memory-pressure handling for the waveform caches (spectrogram tile caches register their own
/// sources). Warnings trim the caches; critical pressure empties them.
public enum RenderMemory {
    private static let source = Mutex<DispatchSourceMemoryPressure?>(nil)

    /// Starts listening for memory pressure (idempotent). `TimelineMetalView` calls this.
    public static func startMonitoring() {
        source.withLock { s in
            guard s == nil else { return }
            let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
            src.setEventHandler { [weak src] in
                guard let event = src?.data else { return }
                if event.contains(.critical) { trimCaches(aggressive: true) } else { trimCaches(aggressive: false) }
            }
            src.activate()
            s = src
        }
    }

    /// Shrinks the waveform column and summary-pyramid caches.
    public static func trimCaches(aggressive: Bool) {
        WaveformColumnCache.shared.removeAll()
        PyramidCache.shared.trim(toBytes: aggressive ? 0 : PyramidCache.shared.byteLimit / 4)
        RenderLog.logger.info("Trimmed waveform caches (aggressive: \(aggressive))")
    }
}
