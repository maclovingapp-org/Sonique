import Foundation
import os

/// Removes what earlier runs of Sonique left behind: working folders of projects that were open when it quit
/// or crashed, and temporary clipboard, share and transcription files.
public enum LeftoverFiles {
    private static let log = Logger(subsystem: "com.macloving.sonique", category: "LeftoverFiles")

    /// - Parameters:
    ///   - workingBase: the folder that holds one working folder (named by a UUID) per open project.
    ///   - temporary: the app's temporary folder.
    ///   - launch: only items last changed before this are touched, so nothing of this run is.
    /// - Returns: how many items were removed.
    @discardableResult
    public static func remove(workingBase: URL, temporary: URL, before launch: Date) -> Int {
        let fm = FileManager.default
        var removed = 0
        func isOld(_ url: URL) -> Bool {
            guard let v = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]),
                  let created = v.creationDate, let modified = v.contentModificationDate else { return false }
            return max(created, modified) < launch
        }
        for folder in (try? fm.contentsOfDirectory(at: workingBase, includingPropertiesForKeys: nil)) ?? [] {
            guard UUID(uuidString: folder.lastPathComponent) != nil, isOld(folder), !hasRecording(folder) else { continue }
            if (try? fm.removeItem(at: folder)) != nil { removed += 1 }
        }
        for item in (try? fm.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? [] {
            let name = item.lastPathComponent
            guard name.hasPrefix("Sonique-") || name.hasPrefix("Share-"), isOld(item) else { continue }
            if (try? fm.removeItem(at: item)) != nil { removed += 1 }
        }
        if removed > 0 { log.info("Removed \(removed) leftover items") }
        return removed
    }

    /// Any file in `Recovery` may be a recording journal. When the folder can't be listed, assume the worst.
    private static func hasRecording(_ folder: URL) -> Bool {
        let recovery = folder.appending(path: "Recovery")
        guard FileManager.default.fileExists(atPath: recovery.path) else { return false }
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: recovery.path) else { return true }
        return !files.isEmpty
    }
}
