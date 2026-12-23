import CLame
import CVorbis
import Foundation
import SoniqueIOLicenses

/// Third-party libraries in Sonique, with their license texts (Settings ▸ Libraries, Help ▸ Acknowledgements).
public enum BundledLibraries {
    public static var all: [(name: String, version: String, license: String)] {
        [
            ("LAME (MP3 encoder)", lameVersion, LicenseResources.text(named: "LAME-COPYING")),
            ("libogg", "1.3.5", LicenseResources.text(named: "libogg-COPYING")),
            ("libvorbis", vorbisVersion, LicenseResources.text(named: "libvorbis-COPYING")),
            ("Sparkle (updates)", "2", LicenseResources.text(named: "Sparkle-LICENSE")),
        ]
    }

    static var lameVersion: String {
        guard let v = get_lame_version() else { return "3.100" }
        return String(cString: v)
    }

    static var vorbisVersion: String {
        guard let v = vorbis_version_string() else { return "1.3.7" }
        // "Xiph.Org libVorbis 1.3.7" → "1.3.7"
        return String(cString: v).split(separator: " ").last.map(String.init) ?? "1.3.7"
    }
}
