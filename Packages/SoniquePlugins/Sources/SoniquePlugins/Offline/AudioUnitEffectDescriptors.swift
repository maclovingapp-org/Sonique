import Foundation
import SoniqueCore
import SoniqueDSP

/// Bridges scanned Audio Units into Sonique's effect catalog (Effect and Generate menus).
public enum AudioUnitEffectDescriptors {
    /// Prefix of AU descriptor IDs: `"au:aufx.dely.appl"`.
    public static let idPrefix = "au:"

    /// The descriptor ID for a component.
    public static func effectID(for id: AudioUnitComponentID) -> String { idPrefix + id.rawValue }

    /// The component a descriptor ID refers to; nil for built-in effects.
    public static func componentID(fromEffectID effectID: String) -> AudioUnitComponentID? {
        guard effectID.hasPrefix(idPrefix) else { return nil }
        return AudioUnitComponentID(rawValue: String(effectID.dropFirst(idPrefix.count)))
    }

    /// An offline-capable descriptor: "Apply" runs `AudioUnitOfflineProcessor` (instantiating the unit
    /// out of process in `prepare`). Parameters are keyed by AU parameter address. Real-time racks
    /// use `AudioUnitInstancePool` / `makeAudioUnitProcessor` instead of `makeRealtime`.
    public static func descriptor(for info: AudioUnitComponentInfo) -> EffectDescriptor {
        let reference = info.reference
        return EffectDescriptor(
            id: effectID(for: info.id),
            name: info.name,
            category: .audioUnit,
            kind: info.kind == .generator ? .generator : .effect,
            summary: info.displayName,
            params: [],
            offline: { parameters in AudioUnitOfflineProcessor(reference: reference, parameters: parameters) }
        )
    }

    /// Descriptors for every enabled component in the catalog.
    @MainActor public static func descriptors(from catalog: AudioUnitCatalog) -> [EffectDescriptor] {
        catalog.search().map(descriptor(for:))
    }
}
