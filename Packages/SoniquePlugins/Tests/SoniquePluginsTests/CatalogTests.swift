import Foundation
import Testing
@testable import SoniquePlugins

@Suite struct CatalogTests {
    @Test func fourCharCodesRoundTrip() {
        #expect(FourCharCode.make("aufx") == 0x6175_6678)
        #expect(FourCharCode.string(0x6175_6678) == "aufx")
        let id = AudioUnitComponentID("aufx", "dely", "appl")
        #expect(id.rawValue == "aufx.dely.appl")
        #expect(AudioUnitComponentID(rawValue: "aufx.dely.appl") == id)
        #expect(AudioUnitComponentID(rawValue: "garbage") == nil)
        #expect(AudioUnitComponentID(Fixtures.reference(id)) == id)
    }

    @Test func scanFindsAppleBuiltInEffects() throws {
        let all = AudioUnitScanner.scan()
        for expected in [Fixtures.delay, Fixtures.lowpass, Fixtures.reverb, Fixtures.limiter] {
            let info = try #require(all.first { $0.id == expected }, "\(expected) missing from scan")
            #expect(info.kind == .effect)
            #expect(info.manufacturerName == "Apple")
            #expect(!info.versionString.isEmpty)
            #expect(info.canLoadInSandbox)
        }
        #expect(all.first { $0.id == Fixtures.delay }?.name == "AUDelay")
        #expect(all.first { $0.id == Fixtures.delay }?.hasCustomView == true)
        #expect(all.contains { $0.id == Fixtures.delay && $0.tags.contains("Delay") })
        // Generators are scanned too; instruments are not.
        #expect(all.contains { $0.kind == .generator && $0.id == Fixtures.speech })
        #expect(!all.contains { $0.id.type == FourCharCode.make("aumu") })
        // Sorted by manufacturer then name, no duplicates.
        #expect(Set(all.map(\.id)).count == all.count)
    }

    @Test @MainActor func searchGroupingFavoritesAndDisabledPersist() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "SoniquePluginsTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AudioUnitPreferencesStore(fileURL: dir.appending(path: "AudioUnitPreferences.json"))

        let catalog = AudioUnitCatalog(store: store, observeRegistrations: false)
        catalog.scanNow()
        #expect(catalog.component(Fixtures.delay) != nil)
        #expect(catalog.search("delay").contains { $0.id == Fixtures.delay })
        #expect(catalog.search("apple lowpass").map(\.id) == [Fixtures.lowpass])
        #expect(catalog.search("lpas").map(\.id) == [Fixtures.lowpass])
        #expect(catalog.generators.allSatisfy { $0.kind == .generator })
        #expect(catalog.effects.allSatisfy { $0.kind != .generator })

        let byMaker = catalog.sections(grouping: .manufacturer)
        #expect(byMaker.contains { $0.title == "Apple" && $0.components.contains { $0.id == Fixtures.reverb } })
        let byType = catalog.sections(grouping: .type)
        #expect(byType.map(\.title).contains(AudioUnitKind.generator.sectionTitle))
        #expect(catalog.sections(grouping: .flat).count == 1)

        catalog.setFavorite(Fixtures.reverb, true)
        catalog.setDisabled(Fixtures.limiter, true)
        catalog.setGrouping(.type)
        #expect(catalog.sections(query: "reverb").first?.title == "Favorites")
        #expect(!catalog.search().contains { $0.id == Fixtures.limiter })
        #expect(catalog.search(includeDisabled: true).contains { $0.id == Fixtures.limiter })

        // A fresh catalog reads the same choices back from disk.
        let reloaded = AudioUnitCatalog(store: store, observeRegistrations: false)
        #expect(reloaded.isFavorite(Fixtures.reverb))
        #expect(reloaded.isDisabled(Fixtures.limiter))
        #expect(reloaded.preferences.grouping == .type)
        let json = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(json.contains("aufx.rvb2.appl"))

        reloaded.toggleFavorite(Fixtures.reverb)
        reloaded.setDisabled(Fixtures.limiter, false)
        #expect(store.load() == AudioUnitPreferences(grouping: .type))
    }

    @Test func descriptorsBridgeIntoEffectCatalog() throws {
        let info = try #require(AudioUnitScanner.component(Fixtures.delay))
        let descriptor = AudioUnitEffectDescriptors.descriptor(for: info)
        #expect(descriptor.id == "au:aufx.dely.appl")
        #expect(descriptor.category == .audioUnit)
        #expect(descriptor.kind == .effect)
        #expect(AudioUnitEffectDescriptors.componentID(fromEffectID: descriptor.id) == Fixtures.delay)
        #expect(AudioUnitEffectDescriptors.componentID(fromEffectID: "normalize") == nil)
        let generator = try #require(AudioUnitScanner.component(Fixtures.speech))
        #expect(AudioUnitEffectDescriptors.descriptor(for: generator).kind == .generator)
    }
}
