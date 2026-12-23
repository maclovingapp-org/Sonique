import Foundation

/// Resource bundle holding the license texts of the third-party libraries bundled in SoniqueIO.
public enum LicenseResources {
    /// The bundle containing `LAME-COPYING.txt`, `libogg-COPYING.txt` and `libvorbis-COPYING.txt`.
    public static var bundle: Bundle { Bundle.module }

    /// The text of a bundled license file (name without `.txt`), or an empty string if missing.
    public static func text(named name: String) -> String {
        guard let url = Bundle.module.url(forResource: name, withExtension: "txt"),
              let data = try? Data(contentsOf: url)
        else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
