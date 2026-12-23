import CSoniqueAURender
import Foundation
import Synchronization

/// Turns real-time crash detection into host notifications.
///
/// An out-of-process unit whose service crashed makes its render block return
/// `kAudioComponentErr_InstanceInvalidated` (on macOS 26/27 the documented
/// `kAudioComponentInstanceInvalidationNotification` is not reliably posted for hosted v2 units).
/// The C render context notices that status on the audio thread, switches itself to the dry
/// path and signals a Mach semaphore. This watcher thread — blocked on that semaphore, so it costs
/// nothing while idle — then marks the affected hosts invalidated, which notifies their handlers
/// and posts `AudioUnitHost.didInvalidateNotification`.
final class AudioUnitCrashWatcher: Sendable {
    static let shared = AudioUnitCrashWatcher()

    private final class WeakProcessor: @unchecked Sendable {
        weak var processor: AudioUnitProcessor?
        init(_ processor: AudioUnitProcessor) { self.processor = processor }
    }

    private let processors = Mutex<[ObjectIdentifier: WeakProcessor]>([:])
    private let started = Atomic<Bool>(false)

    private init() {}

    func register(_ processor: AudioUnitProcessor) {
        processors.withLock { $0[ObjectIdentifier(processor)] = WeakProcessor(processor) }
        startIfNeeded()
    }

    func unregister(_ processor: AudioUnitProcessor) {
        let key = ObjectIdentifier(processor)
        processors.withLock { $0[key] = nil }
    }

    /// Checks every registered processor now (also used by non-real-time detection paths).
    func sweep() {
        let live = processors.withLock { map -> [AudioUnitProcessor] in
            map = map.filter { $0.value.processor != nil }
            return map.values.compactMap(\.processor)
        }
        for processor in live where processor.renderDetectedInvalidation && !processor.host.isInvalidated {
            processor.host.markInvalidated()
        }
    }

    private func startIfNeeded() {
        guard !started.exchange(true, ordering: .acquiringAndReleasing) else { return }
        let thread = Thread { [self] in
            while true {
                SQAUInvalidationWait()
                sweep()
            }
        }
        thread.name = "com.macloving.sonique.au-crash-watcher"
        thread.qualityOfService = .utility
        thread.start()
    }
}
