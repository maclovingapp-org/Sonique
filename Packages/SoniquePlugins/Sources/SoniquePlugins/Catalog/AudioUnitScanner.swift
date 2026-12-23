import AppKit
import AVFAudio
import AudioToolbox
import Foundation

/// Queries the system's Audio Unit registry through `AVAudioUnitComponentManager`.
///
/// Scanning reads the component registrar's cache (it does not open any plug-in), so it is fast
/// and safe to run on a background task. v2 components and v3 app extensions are both listed.
public enum AudioUnitScanner {
    /// The component types Sonique hosts.
    public static let hostedKinds: [AudioUnitKind] = AudioUnitKind.allCases

    /// Every registered effect, music effect and generator, sorted by manufacturer then name.
    public static func scan(kinds: [AudioUnitKind] = hostedKinds) -> [AudioUnitComponentInfo] {
        let state = PluginsLog.signposter.beginInterval("AU scan")
        defer { PluginsLog.signposter.endInterval("AU scan", state) }
        let manager = AVAudioUnitComponentManager.shared()
        var result = [AudioUnitComponentInfo]()
        var seen = Set<AudioUnitComponentID>()
        for kind in kinds {
            let wildcard = AudioComponentDescription(type: kind.componentType, subtype: 0, manufacturer: 0)
            for component in manager.components(matching: wildcard) {
                let info = makeInfo(component, kind: kind)
                if seen.insert(info.id).inserted { result.append(info) }
            }
        }
        result.sort { ($0.manufacturerName.localizedLowercase, $0.name.localizedLowercase) < ($1.manufacturerName.localizedLowercase, $1.name.localizedLowercase) }
        PluginsLog.catalog.info("Scanned \(result.count) Audio Units")
        return result
    }

    /// Looks up one component; nil when it is not registered.
    public static func component(_ id: AudioUnitComponentID) -> AudioUnitComponentInfo? {
        guard let kind = AudioUnitKind(componentType: id.type) else { return nil }
        let component = AVAudioUnitComponentManager.shared().components(matching: id.componentDescription).first
        return component.map { makeInfo($0, kind: kind) }
    }

    /// Whether any component with this ID is registered (hosted kind or not).
    public static func isRegistered(_ id: AudioUnitComponentID) -> Bool {
        var description = id.componentDescription
        return AudioComponentFindNext(nil, &description) != nil
    }

    /// The component's icon (its app extension's or bundle's icon), when it has one.
    @MainActor public static func icon(for id: AudioUnitComponentID) -> NSImage? {
        AVAudioUnitComponentManager.shared().components(matching: id.componentDescription).first?.icon
    }

    /// Standard localized tag names ("Delay", "Reverb", …) for tag-based grouping and filters.
    public static var standardTags: [String] {
        AVAudioUnitComponentManager.shared().standardLocalizedTagNames
    }

    private static func makeInfo(_ component: AVAudioUnitComponent, kind: AudioUnitKind) -> AudioUnitComponentInfo {
        let description = component.audioComponentDescription
        let flags = AudioComponentFlags(rawValue: description.componentFlags)
        return AudioUnitComponentInfo(
            id: AudioUnitComponentID(type: description.componentType, subtype: description.componentSubType, manufacturer: description.componentManufacturer),
            kind: kind,
            name: component.name,
            manufacturerName: component.manufacturerName,
            version: UInt32(truncatingIfNeeded: component.version),
            versionString: component.versionString,
            hasCustomView: component.hasCustomView,
            tags: component.allTagNames,
            isV3: flags.contains(.isV3AudioUnit),
            isSandboxSafe: component.isSandboxSafe || flags.contains(.sandboxSafe),
            passesValidation: component.passesAUVal,
            typeName: component.localizedTypeName
        )
    }
}
