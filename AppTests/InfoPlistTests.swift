import Foundation
import Testing

/// §6.3: the only privacy usage string Sonique ships is the microphone's.
@Suite struct InfoPlistTests {
    let info = Bundle(identifier: "com.macloving.sonique")?.infoDictionary ?? Bundle.main.infoDictionary ?? [:]

    @Test func onlyMicrophoneUsageDescription() {
        let usageKeys = info.keys.filter { $0.hasPrefix("NS") && $0.hasSuffix("UsageDescription") }
        #expect(usageKeys == ["NSMicrophoneUsageDescription"])
        #expect((info["NSMicrophoneUsageDescription"] as? String)?.contains("never leaves your Mac") == true)
    }

    @Test func documentTypeAndVersioning() {
        #expect(info["CFBundleIdentifier"] as? String == "com.macloving.sonique")
        #expect((info["CFBundleShortVersionString"] as? String)?.isEmpty == false)
        #expect(Int(info["CFBundleVersion"] as? String ?? "") != nil)
        #expect(info["SUFeedURL"] == nil) // MaclovingKit sets the feed
        #expect((info["SUPublicEDKey"] as? String)?.count == 44)
        #expect(info["NSHumanReadableCopyright"] as? String == "© 2026 Macloving, a Space Cherries LLC product. All rights reserved.")
        let exported = info["UTExportedTypeDeclarations"] as? [[String: Any]] ?? []
        #expect(exported.contains { $0["UTTypeIdentifier"] as? String == "com.macloving.sonique.project" })
    }
}
