import Foundation
import os

/// Logging and signposts for Audio Unit hosting (subsystem `com.macloving.sonique`).
enum PluginsLog {
    static let subsystem = "com.macloving.sonique"
    static let hosting = Logger(subsystem: subsystem, category: "AudioUnitHosting")
    static let catalog = Logger(subsystem: subsystem, category: "AudioUnitCatalog")
    static let presets = Logger(subsystem: subsystem, category: "AudioUnitPresets")
    static let signposter = OSSignposter(subsystem: subsystem, category: "AudioUnits")
}
