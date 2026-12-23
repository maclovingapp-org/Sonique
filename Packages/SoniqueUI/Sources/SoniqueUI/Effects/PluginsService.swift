import AppKit
import SoniqueCore
import SoniqueDSP
import SoniquePlugins

/// App-wide Audio Unit catalog (scanned lazily) and the AU sections of the effect menus.
@MainActor
public final class PluginsService {
    public static let shared = PluginsService()
    public private(set) lazy var catalog = AudioUnitCatalog()
    private var scanned = false

    /// Starts the first scan in the background (called when menus or the rack need it).
    public func ensureScanned() {
        guard !scanned, AppSettings.shared.prefs.effects.scanAudioUnits else { return }
        scanned = true
        Task { await catalog.rescan() }
    }

    func install() {
        EffectMenus.audioUnitItems = { [weak self] kind, menu in
            guard let self else { return }
            self.ensureScanned()
            let kinds: Set<AudioUnitKind> = kind == .generator ? [.generator] : [.effect, .musicEffect]
            let sections = self.catalog.sections(kinds: kinds)
            if sections.isEmpty {
                let item = NSMenuItem(title: self.catalog.isScanning ? "Scanning Audio Units…" : "No Audio Units Found", action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
                return
            }
            for section in sections {
                let sub = NSMenu(title: section.title)
                for c in section.components {
                    sub.addItem(ClosureMenuItem(c.name + (c.canLoadInSandbox ? "" : " (can't be used in Sonique)"), enabled: c.canLoadInSandbox) {
                        guard let doc = AppController.shared.currentDocument else { return }
                        if kind == .generator {
                            doc.applyAudioUnitOffline(c, generator: true)
                        } else {
                            doc.addRackAudioUnit(c.reference)
                        }
                    })
                }
                let item = NSMenuItem(title: section.title, action: nil, keyEquivalent: "")
                item.submenu = sub
                menu.addItem(item)
            }
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Rescan Audio Units") { Task { await self.catalog.rescan() } })
        }
    }
}

extension DocumentModel {
    /// Applies an Audio Unit destructively to the selection (effects) or generates at the cursor.
    public func applyAudioUnitOffline(_ component: AudioUnitComponentInfo, generator: Bool) {
        // Opening a unit that isn't sandbox-safe makes macOS ask to lower Sonique's security; never ask.
        guard component.canLoadInSandbox else {
            toast("\(component.name) can't run inside Sonique's sandbox.", style: .warning)
            return
        }
        let d = AudioUnitEffectDescriptors.descriptor(for: component)
        if generator {
            applyGenerator(d, parameters: EffectParameters(), duration: selection.isCursor ? 10 : selection.duration)
        } else {
            applyDescriptorDirectly(d, parameters: EffectParameters())
        }
    }
}
