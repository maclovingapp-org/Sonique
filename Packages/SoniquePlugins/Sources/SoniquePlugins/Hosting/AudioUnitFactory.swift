import Foundation
import SoniqueCore
import SoniqueDSP

/// The audio engine's injection point for Audio Unit rack effects.
///
/// Synchronous from the caller's perspective: instances are normally preloaded asynchronously by
/// `AudioUnitInstancePool.shared` (see `synchronize(with:)`), so this is a dictionary lookup plus
/// `prepare`. When nothing is pooled it instantiates on the spot — blocking (bounded by a timeout)
/// off the main thread; on the main thread it starts a background load and returns nil so the
/// engine skips the effect until its next graph rebuild. Returns nil for disabled, missing,
/// crashed or unpreparable units.
public func makeAudioUnitProcessor(for reference: AudioUnitReference, sampleRate: Double, maxFrames: Int, channels: Int) -> (any RealtimeProcessor)? {
    AudioUnitProcessorFactory.make(reference: reference, instanceID: nil, pool: .shared, sampleRate: sampleRate, maxFrames: maxFrames, channels: channels)
}

/// Preferred overload when the engine has the rack's `EffectInstance`: resolves the exact pooled
/// instance by `EffectInstance.id`.
public func makeAudioUnitProcessor(for instance: EffectInstance, sampleRate: Double, maxFrames: Int, channels: Int) -> (any RealtimeProcessor)? {
    guard let reference = instance.audioUnit else { return nil }
    let processor = AudioUnitProcessorFactory.make(reference: reference, instanceID: instance.id, pool: .shared, sampleRate: sampleRate, maxFrames: maxFrames, channels: channels)
    processor?.setParameters(instance.parameters)
    return processor
}

enum AudioUnitProcessorFactory {
    /// Upper bound for an on-demand (not preloaded) instantiation.
    static let onDemandTimeout: Duration = .seconds(5)

    static func make(reference: AudioUnitReference, instanceID: UUID?, pool: AudioUnitInstancePool, sampleRate: Double, maxFrames: Int, channels: Int) -> AudioUnitProcessor? {
        let id = AudioUnitComponentID(reference)
        guard !pool.disabledComponents.contains(id) else { return nil }
        var processor = instanceID.flatMap { pool.processor(for: $0) } ?? pool.processor(matching: reference)
        if processor == nil {
            processor = loadOnDemand(reference: reference, instanceID: instanceID, pool: pool)
        }
        guard let processor, !processor.isInvalidated else { return nil }
        processor.prepare(sampleRate: sampleRate, maximumFrames: maxFrames, channelCount: channels)
        return processor.isPrepared ? processor : nil
    }

    private static func loadOnDemand(reference: AudioUnitReference, instanceID: UUID?, pool: AudioUnitInstancePool) -> AudioUnitProcessor? {
        let key = instanceID ?? UUID()
        if Thread.isMainThread {
            // Never block the main thread on instantiation: load in the background for the next rebuild.
            Task.detached(priority: .userInitiated) { _ = try? await pool.preload(instanceID: key, reference: reference) }
            return nil
        }
        do {
            let host = try AudioUnitHost.loadBlocking(reference, policy: pool.policy, timeout: onDemandTimeout)
            let processor = AudioUnitProcessor(host: host)
            pool.register(processor, for: key)
            return processor
        } catch {
            PluginsLog.hosting.error("On-demand load of \(AudioUnitComponentID(reference).rawValue, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
