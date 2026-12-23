import Foundation

/// Paths as people read them: the user's real home folder shown as "~" (A-36). In the sandbox
/// `NSHomeDirectory()` is the app's container, so it can't be used for this.
enum PathDisplay {
    /// The user's home folder, from the account record rather than the sandboxed environment.
    static var realHome: String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }

    static func abbreviate(_ url: URL) -> String { abbreviate(url.path(percentEncoded: false), home: realHome) }

    static func abbreviate(_ path: String, home: String) -> String {
        let h = home.hasSuffix("/") ? String(home.dropLast()) : home
        guard !h.isEmpty, path == h || path.hasPrefix(h + "/") else { return path }
        return "~" + path.dropFirst(h.count)
    }
}
